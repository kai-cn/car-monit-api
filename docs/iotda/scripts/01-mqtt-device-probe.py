#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MQTT 设备接入 IoTDA 验证脚本。

@description 用最小依赖（仅标准库）验证华为云 IoTDA 的 MQTT 密钥鉴权，并可选做
             订阅命令主题 / 上报属性，把每一步的原始报文与结论写成证据文件。
@author workbuddy
@date 2026-12-14
@usage
    # 仅鉴权验证（默认）
    python3 01-mqtt-device-probe.py

    # 指定设备（推荐用环境变量，避免凭据进 shell history）
    IOTDA_DEVICE_ID=xxx IOTDA_DEVICE_SECRET=yyy python3 01-mqtt-device-probe.py

    # 鉴权 + 订阅命令主题 + 上报一条属性
    python3 01-mqtt-device-probe.py --subscribe --publish

设计说明
--------
1. 密码算法（华为 IoTDA 密钥鉴权）：
       ClientId = {deviceId}_0_0_{yyyyMMddHH}     ← 时间戳取 UTC，精确到小时
       Username = {deviceId}
       Password = hex( HMAC-SHA256( key = 时间戳字符串, msg = deviceSecret ) )   ← 小写
   注意 key 与 msg 的位置与直觉相反：**时间戳是 key，secret 是 message**。
   这是实测反推确认的口径，写反了一律返回 rc=4。

2. 接入点必须用「实例专属接入点」，不能用共享接入点：
       专属：{instance}.st1.iotda-device.cn-north-4.myhuaweicloud.com
       共享：iot-mqtts.cn-north-4.myhuaweicloud.com   ← 不认专属实例下的设备，同样返回 rc=4
   rc=4 是「设备不存在或密钥不匹配」的通用码，接入点错了也报这个，极易误判。

3. 本脚本只做验证，不产生持久副作用（订阅与上报都是可选的、幂等的）。
"""

import argparse
import hashlib
import hmac
import json
import os
import socket
import ssl
import struct
import sys
import time
from datetime import datetime, timezone

# ---- 默认值：接入点与设备 ID 可入库，密钥一律不写入仓库 ----
# 密钥请通过环境变量 IOTDA_DEVICE_SECRET 传入，或在命令行 --secret 指定。
# 本仓库曾因公开仓库暴露明文凭据出过事故（docs/v3/review/09-public-repo-hardening.md），
# 因此这里刻意不提供默认密钥——宁可多一步 export，也不要让凭据进 git。
DEFAULT_HOST = "e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com"
DEFAULT_PORT = 8883
DEFAULT_DEVICE_ID = "6b1ebd29cbb0cf6bb9a07e1f_dev001"

CONNACK_NAMES = {
    0: "ACCEPTED",
    1: "unacceptable protocol version",
    2: "identifier rejected",
    3: "server unavailable",
    4: "bad username or password",
    5: "not authorized",
}


# ============ MQTT 3.1.1 报文构造（最小实现，避免引入 paho 依赖） ============

def enc_len(n: int) -> bytes:
    """MQTT 剩余长度变长编码。"""
    out = b""
    while True:
        b = n % 128
        n //= 128
        if n > 0:
            out += bytes([b | 0x80])
        else:
            out += bytes([b])
            return out


def enc_str(s) -> bytes:
    """MQTT UTF-8 字符串：2 字节大端长度前缀 + 内容。"""
    if isinstance(s, str):
        s = s.encode("utf-8")
    return struct.pack("!H", len(s)) + s


def build_connect(client_id: str, username: str, password: str, keepalive: int = 120) -> bytes:
    """构造 CONNECT 报文（clean session + username + password）。"""
    flags = 0x02  # clean session
    flags |= 0x80  # has username
    flags |= 0x40  # has password
    payload = enc_str(client_id) + enc_str(username) + enc_str(password)
    var = enc_str("MQTT") + bytes([4]) + bytes([flags]) + struct.pack("!H", keepalive)
    body = var + payload
    return bytes([0x10]) + enc_len(len(body)) + body


def build_subscribe(pkt_id: int, topic: str, qos: int = 0) -> bytes:
    """构造 SUBSCRIBE 报文。"""
    body = struct.pack("!H", pkt_id) + enc_str(topic) + bytes([qos])
    return bytes([0x82]) + enc_len(len(body)) + body


def build_publish(topic: str, payload: bytes, qos: int = 0) -> bytes:
    """构造 PUBLISH 报文（QoS0）。"""
    body = enc_str(topic) + payload
    return bytes([0x30]) + enc_len(len(body)) + body


def read_packet(sock) -> tuple:
    """读一个 MQTT 报文，返回 (类型, 标志, 载荷)。"""
    head = sock.recv(1)
    if not head:
        return (None, None, b"")
    pkt_type = head[0] >> 4
    flags = head[0] & 0x0F
    mult, val = 1, 0
    while True:
        b = sock.recv(1)
        if not b:
            return (pkt_type, flags, b"")
        val += (b[0] & 0x7F) * mult
        mult *= 128
        if not (b[0] & 0x80):
            break
    body = b""
    while len(body) < val:
        chunk = sock.recv(val - len(body))
        if not chunk:
            break
        body += chunk
    return (pkt_type, flags, body)


# ============ 鉴权计算 ============

def build_credentials(device_id: str, secret: str) -> dict:
    """按华为 IoTDA 密钥鉴权口径计算三要素。"""
    ts = datetime.now(timezone.utc).strftime("%Y%m%d%H")
    client_id = f"{device_id}_0_0_{ts}"
    # 关键：key=时间戳，msg=secret
    digest = hmac.new(ts.encode("utf-8"), secret.encode("utf-8"), hashlib.sha256).hexdigest()
    return {
        "timestamp": ts,
        "clientId": client_id,
        "username": device_id,
        "password": digest,
    }


# ============ 主流程 ============

class Evidence:
    """证据记录器：同时写屏幕与文件。"""

    def __init__(self, path):
        self.path = path
        os.makedirs(os.path.dirname(path), exist_ok=True) if os.path.dirname(path) else None
        self.fh = open(path, "w", encoding="utf-8")

    def log(self, msg=""):
        print(msg)
        self.fh.write(str(msg) + "\n")
        self.fh.flush()

    def section(self, title):
        self.log("")
        self.log(f"===== {title} =====")

    def close(self):
        self.fh.close()


def main():
    ap = argparse.ArgumentParser(description="IoTDA MQTT 设备接入验证")
    ap.add_argument("--host", default=os.environ.get("IOTDA_HOST", DEFAULT_HOST))
    ap.add_argument("--port", type=int, default=int(os.environ.get("IOTDA_PORT", DEFAULT_PORT)))
    ap.add_argument("--device-id", default=os.environ.get("IOTDA_DEVICE_ID", DEFAULT_DEVICE_ID))
    ap.add_argument("--secret", default=os.environ.get("IOTDA_DEVICE_SECRET", ""))
    ap.add_argument("--subscribe", action="store_true", help="订阅命令下行主题")
    ap.add_argument("--publish", action="store_true", help="上报一条属性，验证上行")
    ap.add_argument("--wait", type=int, default=3, help="订阅后保持连接的秒数")
    ap.add_argument("--out", default=None, help="证据输出路径")
    args = ap.parse_args()

    if not args.secret:
        print("ERROR: 缺少设备密钥。", file=sys.stderr)
        print("", file=sys.stderr)
        print("请从 IoTDA 控制台「设备详情 → 接入信息」获取设备密钥，然后：", file=sys.stderr)
        print("  export IOTDA_DEVICE_SECRET='<你的密钥>'", file=sys.stderr)
        print("  或  python3 01-mqtt-device-probe.py --secret '<你的密钥>'", file=sys.stderr)
        print("", file=sys.stderr)
        print("密钥不入库：本仓库有过公开仓库暴露明文凭据的事故记录。", file=sys.stderr)
        return 2

    stamp = datetime.now().strftime("%Y%m%d")
    out = args.out or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                                   "evidence", f"{stamp}-mqtt-device-probe.txt")
    ev = Evidence(out)

    ev.log("IoTDA MQTT 设备接入验证")
    ev.log(f"执行时间: {datetime.now().strftime('%Y-%m-%d %H:%M:%S %z')}")
    ev.log(f"接入点: {args.host}:{args.port}")
    ev.log(f"设备: {args.device_id}")

    # ---- 步骤 1：凭据计算 ----
    ev.section("1. 凭据计算（算法自检）")
    cred = build_credentials(args.device_id, args.secret)
    ev.log(f"UTC 时间戳(小时): {cred['timestamp']}")
    ev.log(f"ClientId: {cred['clientId']}")
    ev.log(f"Username: {cred['username']}")
    ev.log(f"Password: {cred['password']}")
    ev.log("算法: hex(HMAC-SHA256(key=时间戳, msg=deviceSecret))，小写")
    ev.log(f"Secret 长度: {len(args.secret)} 字符（用于确认没被截断）")

    # ---- 步骤 2：TLS 连接 ----
    ev.section("2. TLS 连接")
    try:
        raw = socket.create_connection((args.host, args.port), timeout=15)
    except Exception as e:
        ev.log(f"FAIL: TCP 连接失败 -> {e}")
        ev.log("排查：公司网络可能拦截 8883；确认接入点域名是否为实例专属接入点")
        ev.close()
        return 1
    ctx = ssl.create_default_context()
    try:
        sock = ctx.wrap_socket(raw, server_hostname=args.host)
        ev.log(f"OK: TLS 握手成功，协议 {sock.version()}")
        ev.log(f"    证书主题: {dict(x[0] for x in sock.getpeercert().get('subject', []))}")
    except Exception as e:
        ev.log(f"FAIL: TLS 握手失败 -> {e}")
        raw.close()
        ev.close()
        return 1

    sock.settimeout(15)

    # ---- 步骤 3：CONNECT ----
    ev.section("3. MQTT CONNECT")
    sock.sendall(build_connect(cred["clientId"], cred["username"], cred["password"]))
    pkt_type, _, body = read_packet(sock)
    if pkt_type != 2 or len(body) < 2:
        ev.log(f"FAIL: 未收到 CONNACK（pkt_type={pkt_type}）")
        sock.close()
        ev.close()
        return 1
    rc = body[1]
    ev.log(f"CONNACK: rc={rc} {CONNACK_NAMES.get(rc, '?')}")
    if rc != 0:
        ev.log("")
        ev.log("常见原因（按概率排序）：")
        ev.log("  1. 接入点用错：共享接入点不认专属实例下的设备，必须用 {instance}.st1.iotda-device...")
        ev.log("  2. 密码算法反了：必须是 key=时间戳 / msg=secret，不是反过来")
        ev.log("  3. ClientId 时间戳格式不对：必须 yyyyMMddHH 且为 UTC")
        ev.log("  4. 设备未激活或密钥已重置")
        sock.close()
        ev.close()
        return 1
    ev.log("OK: 鉴权通过")

    # ---- 步骤 4：订阅命令主题 ----
    if args.subscribe:
        ev.section("4. 订阅命令下行主题")
        topic = f"$oc/devices/{args.device_id}/sys/commands/#"
        sock.sendall(build_subscribe(1, topic))
        pkt_type, _, body = read_packet(sock)
        if pkt_type == 9 and len(body) >= 2:
            granted = body[1]
            if granted == 0x80:
                ev.log(f"FAIL: 订阅被拒（SUBACK 0x80），主题 {topic}")
            else:
                ev.log(f"OK: SUBACK granted QoS={granted}，主题 {topic}")
        else:
            ev.log(f"WARN: 未收到预期 SUBACK（pkt_type={pkt_type}）")

    # ---- 步骤 5：上报属性 ----
    if args.publish:
        ev.section("5. 上报属性（验证上行）")
        topic = f"$oc/devices/{args.device_id}/sys/properties/report"
        payload = json.dumps({
            "services": [{
                "service_id": "GantryCapture",
                "properties": {
                    "big_id": f"PROBE-{int(time.time())}",
                    "snapshottime": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                    "platenumber": "赣B21E85",
                    "gantrycode": "PROBE-GANTRY",
                    "direction": 0,
                },
            }],
        }, ensure_ascii=False).encode("utf-8")
        sock.sendall(build_publish(topic, payload))
        ev.log(f"PUBLISH -> {topic}")
        ev.log(f"payload: {payload.decode('utf-8')}")
        ev.log("说明：QoS0 无 PUBACK。上行是否成功需在控制台「设备详情 → 消息跟踪」核对。")

    # ---- 步骤 6：保持连接，收集下行 ----
    if args.subscribe and args.wait > 0:
        ev.section(f"6. 保持连接 {args.wait}s，等待下行命令")
        deadline = time.time() + args.wait
        got = 0
        while time.time() < deadline:
            sock.settimeout(max(0.5, deadline - time.time()))
            try:
                pkt_type, flags, body = read_packet(sock)
            except socket.timeout:
                break
            except Exception as e:
                ev.log(f"读取出错: {e}")
                break
            if pkt_type is None:
                break
            if pkt_type == 3:  # PUBLISH
                # 解析主题
                tlen = struct.unpack("!H", body[:2])[0]
                got_topic = body[2:2 + tlen].decode("utf-8", "replace")
                got_payload = body[2 + tlen:]
                ev.log(f"收到下行 PUBLISH")
                ev.log(f"  topic: {got_topic}")
                ev.log(f"  payload: {got_payload.decode('utf-8', 'replace')}")
                got += 1
            elif pkt_type == 13:  # PINGRESP
                continue
        if got == 0:
            ev.log("未收到下行命令（正常：需在控制台主动下发）")

    # ---- 收尾 ----
    ev.section("结论")
    ev.log("PASS: 设备接入链路验证通过（CONNACK rc=0）")
    ev.log("")
    ev.log(f"证据已写入: {out}")

    try:
        sock.sendall(b"\xe0\x00")  # DISCONNECT
    except Exception:
        pass
    sock.close()
    ev.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
