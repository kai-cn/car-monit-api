#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""IoTDA 出网端口探测。

@description 分别验证设备侧（MQTT 8883）与应用侧（AMQP 5671）的连通性与 TLS 握手，
             并给出每个端口失败的排查方向。用于在动手写桥接代码前确认网络放行。
@author workbuddy
@date 2026-12-14
@usage
    python3 05-amqp-port-probe.py
    python3 05-amqp-port-probe.py --instance e4f7c293dc --region cn-north-4

端口口径（实测确认）
--------------------
设备侧：{instance}.st1.iotda-device.{region}.myhuaweicloud.com
        8883 = MQTT over TLS（推荐）
        1883 = MQTT 明文（部分环境开放）

应用侧：{instance}.st1.iotda-app.{region}.myhuaweicloud.com
        5671 = AMQP over TLS（数据订阅唯一可用端口）
        5672 = AMQP 明文（实测不通，只开放 TLS）

共享接入点（**不能**用于专属实例下的设备，仅作对照）：
        iot-mqtts.{region}.myhuaweicloud.com:8883
"""

import argparse
import socket
import ssl
import sys
from datetime import datetime

RESULTS = []


def probe(host, port, desc, do_tls=True, timeout=10):
    """探测单个 host:port，返回 (ok, detail)。"""
    try:
        s = socket.create_connection((host, port), timeout=timeout)
    except socket.timeout:
        return False, "TIMEOUT（网络不通或被防火墙静默丢包）"
    except ConnectionRefusedError:
        return False, "REFUSED（端口未开放）"
    except OSError as e:
        return False, f"ERROR {e}"

    if not do_tls:
        s.close()
        return True, "TCP 可达（未做 TLS 握手）"

    try:
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        t = ctx.wrap_socket(s, server_hostname=host)
        ver = t.version()
        cert = t.getpeercert(binary_form=True)
        t.close()
        return True, f"TLS 握手成功 {ver}，证书 {len(cert) if cert else 0} 字节"
    except Exception as e:
        try:
            s.close()
        except Exception:
            pass
        return False, f"TCP 通但 TLS 握手失败: {e}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--instance", default="e4f7c293dc",
                    help="IoTDA 实例 ID（控制台实例详情可见，形如 e4f7c293dc）")
    ap.add_argument("--region", default="cn-north-4", help="区域，默认华北-北京四")
    ap.add_argument("--out", default=None, help="证据输出路径")
    args = ap.parse_args()

    dev_host = f"{args.instance}.st1.iotda-device.{args.region}.myhuaweicloud.com"
    app_host = f"{args.instance}.st1.iotda-app.{args.region}.myhuaweicloud.com"
    shared = f"iot-mqtts.{args.region}.myhuaweicloud.com"

    targets = [
        (dev_host, 8883, "设备侧 MQTT/TLS（鉴权与上报）", True),
        (dev_host, 1883, "设备侧 MQTT 明文", False),
        (app_host, 5671, "应用侧 AMQP/TLS（数据订阅，桥接用）", True),
        (app_host, 5672, "应用侧 AMQP 明文", False),
        (shared, 8883, "共享接入点（对照，不能接专属实例设备）", True),
    ]

    out = args.out
    fh = None
    if out:
        import os
        os.makedirs(os.path.dirname(out), exist_ok=True) if os.path.dirname(out) else None
        fh = open(out, "w", encoding="utf-8")

    def emit(line=""):
        print(line)
        if fh:
            fh.write(line + "\n")
            fh.flush()

    emit("IoTDA 出网端口探测")
    emit(f"执行时间: {datetime.now().strftime('%Y-%m-%d %H:%M:%S %z')}")
    emit(f"实例: {args.instance}  区域: {args.region}")
    emit("=" * 84)

    critical_fail = 0
    for host, port, desc, tls in targets:
        ok, detail = probe(host, port, desc, tls)
        mark = "OK  " if ok else "FAIL"
        emit(f"  [{mark}] {port:<5} {desc}")
        emit(f"         {host}")
        emit(f"         └─ {detail}")
        RESULTS.append((ok, port, desc, detail))
        # 8883 与 5671 是硬性依赖
        if not ok and port in (8883, 5671):
            critical_fail += 1

    emit("=" * 84)
    emit("")
    emit("判读说明：")
    emit("  * 8883 不通 → 设备无法接入，先查公司网络/代理是否拦截该端口")
    emit("  * 5671 不通 → 桥接无法订阅，路径 A 不可行（5672 明文本来就不开放，属正常）")
    emit("  * 共享接入点 8883 通但专属接入点不通 → 域名拼错，核对实例 ID")
    emit("")
    if critical_fail == 0:
        emit("PASS: 关键端口（8883 / 5671）均可达")
    else:
        emit(f"FAIL: {critical_fail} 个关键端口不可达")

    if fh:
        fh.close()
    return 0 if critical_fail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
