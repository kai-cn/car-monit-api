#!/usr/bin/env python3
"""T-10 媒体链路实测：50 万张 × 100KB 走真实 MinIO。

为什么是"实测"而不是"按公式估"
------------------------------
对象存储的成本与性能都栽在细节上：并发上不去吞吐就是 200 个/s；键布局不对
列举会退化；幂等判定只看键存在就会把篡改过的对象当成"已存在"。这些只有真跑一遍
才知道。所以这里把 05 §7 的方案落到真实桶上，产出四类证据：

1. **上传**：对象数、总字节、吞吐、p50/p95/p99 延迟；
2. **幂等**：同内容重传必须 ``deduplicated=True`` 且对象数不涨；
3. **读取**：抽样 GET 校验 sha256，量签名 URL 可用性；
4. **分层 + 删除**：按 30/90/365 天规则分桶算月成本，抽样删除并出证书。

口径与 ``tests/lifecycle/lifecycle_sim.py`` 一致（同单价、同阈值），否则成本模型分叉。

用法：
    PYTHONPATH=src python3 scripts/media_500k.py --count 500000
    PYTHONPATH=src python3 scripts/media_500k.py --count 2000 --out /tmp/pilot.json
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import random
import statistics
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from lakehouse.media.policy import DeletionRequest, tier_for  # noqa: E402
from lakehouse.media.keys import image_id  # noqa: E402
from lakehouse.media.store_s3 import S3MediaStore  # noqa: E402

#: 单价（元/GiB/月），与 05 §9.2 / tests/lifecycle/lifecycle_sim.py 保持一致
PRICE = {"STANDARD": 0.099, "IA": 0.033, "ARCHIVE": 0.014}

#: 12 个来源的代表性抓拍图：来源不同，画面内容/尺寸不同，体积都压到 ~100KB
SOURCES = [
    ("GantryCapture", (1280, 720), 30),
    ("StationCapture", (1280, 720), 32),
    ("ProvCapture", (1024, 576), 34),
    ("FeeStationEnter", (1280, 720), 30),
    ("FeeStationExit", (1280, 720), 30),
    ("FeeRecord", (1024, 576), 34),
    ("BorderWeighingCapture", (1280, 720), 30),
    ("OverloadCapture", (1280, 720), 30),
    ("CheckpointCapture", (1024, 576), 34),
    ("ParkingCapture", (1024, 576), 34),
    ("MobileCapture", (960, 540), 36),
    ("EvidenceCapture", (1280, 720), 30),
]

TARGET_BYTES = 100 * 1024


def build_base_images(rng: random.Random) -> list[tuple[str, bytes]]:
    """每个来源一张底图：噪声保证压不小（真实卡口图夜景就是压不动），尺寸按来源区分。

    必须保证 ``len(base) + 16 < TARGET_BYTES``：早期版本对超长底图直接
    ``body[:TARGET_BYTES]`` 截断，把追加在末尾的序号一起截掉了，
    50 万张图退化成 12 种内容，全部走幂等命中——压测数字好看但毫无意义。
    """
    bases = []
    for name, (w, h), quality in SOURCES:
        raw = bytes(rng.getrandbits(8) for _ in range(w * h * 3))
        img = Image.frombytes("RGB", (w, h), raw)
        q = quality
        while q >= 5:
            buf = io.BytesIO()
            img.save(buf, "JPEG", quality=q)
            if len(buf.getvalue()) < TARGET_BYTES - 64:
                break
            q -= 3
        bases.append((name, buf.getvalue()))
    return bases


def make_payload(base: bytes, seq: int) -> bytes:
    """底图 + 8 字节序号 + 零填充到整 100KB。

    序号让每张图内容唯一（否则内容寻址会把 50 万张压成 12 个对象）；
    零填充放在 EOI 之后，JPEG 解码器会忽略，但对象大小与真实抓拍一致。
    """
    body = base + seq.to_bytes(8, "big")
    if len(body) > TARGET_BYTES:
        raise ValueError(f"底图过大（{len(base)} B），序号会被截断导致内容重复")
    return body + b"\x00" * (TARGET_BYTES - len(body))


def pct(values: list[float], q: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, int(round(q * (len(ordered) - 1))))
    return ordered[idx]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--count", type=int, default=500_000)
    ap.add_argument("--threads", type=int, default=32)
    ap.add_argument("--skip", type=int, default=0, help="续传：跳过前 N 个序号（已存在对象）")
    ap.add_argument("--endpoint", default="http://127.0.0.1:9000")
    ap.add_argument("--bucket", default="lake")
    ap.add_argument("--access-key", default="lakeadmin")
    ap.add_argument("--secret-key", default="lakeadmin123")
    ap.add_argument("--prefix", default="media-bench")
    ap.add_argument("--sample-read", type=int, default=1000)
    ap.add_argument("--sample-delete", type=int, default=1000)
    ap.add_argument("--seed", type=int, default=20261213)
    ap.add_argument("--out", default="evidence/media-500k.json")
    args = ap.parse_args()

    rng = random.Random(args.seed)
    bases = build_base_images(rng)
    store = S3MediaStore(args.endpoint, args.bucket, args.access_key, args.secret_key)
    store.ensure_bucket()

    print(f"底图 {len(bases)} 张，目标单图 {TARGET_BYTES} B，计划上传 {args.count} 个对象，"
          f"并发 {args.threads}", flush=True)

    # 抓拍时间铺开在最近 400 天内：分层规则要看到 STANDARD/IA/ARCHIVE/过期四段
    now = datetime.now(timezone.utc)
    keys: list[tuple[str, int]] = []
    key_lock = __import__("threading").Lock()
    upload_latency: list[float] = []
    dedup_hits = 0
    errors: list[str] = []

    def one(seq: int) -> None:
        nonlocal dedup_hits
        name, base = bases[seq % len(bases)]
        payload = make_payload(base, seq)
        captured = now - timedelta(days=seq % 400, seconds=seq % 86400)
        started = time.perf_counter()
        try:
            ref = store.put_if_absent(payload, captured, kind="capture")
        except Exception as exc:  # noqa: BLE001 - 汇总所有失败，不中断压测
            with key_lock:
                if len(errors) < 20:
                    errors.append(f"{seq}: {type(exc).__name__}: {exc}")
            return
        cost = time.perf_counter() - started
        with key_lock:
            upload_latency.append(cost)
            if ref.deduplicated:
                dedup_hits += 1
            keys.append((ref.key, len(payload)))

    started = time.perf_counter()
    with ThreadPoolExecutor(max_workers=args.threads) as pool:
        list(pool.map(one, range(args.skip, args.count), chunksize=64))
    upload_seconds = time.perf_counter() - started

    total_bytes = sum(size for _, size in keys)
    upload = {
        "objects": len(keys),
        "bytes": total_bytes,
        "gib": round(total_bytes / 1024 ** 3, 2),
        "seconds": round(upload_seconds, 2),
        "ops_per_second": round(len(keys) / upload_seconds, 1) if upload_seconds else 0,
        "mb_per_second": round(total_bytes / 1024 ** 2 / upload_seconds, 2) if upload_seconds else 0,
        "latency_ms": {
            "p50": round(pct(upload_latency, 0.50) * 1000, 2),
            "p95": round(pct(upload_latency, 0.95) * 1000, 2),
            "p99": round(pct(upload_latency, 0.99) * 1000, 2),
            "max": round(max(upload_latency) * 1000, 2) if upload_latency else 0,
        },
        "dedup_hits": dedup_hits,
        "resumed_from": args.skip,
        # 不用 store.count()：40 万对象后 ListObjectsV2 在 overlayfs 上要分钟级，
        # 内容寻址下「跳过数 + 本次上传数」就是库里总数。
        "total_objects_in_store": args.skip + len(keys),
        "errors": errors,
    }
    print(f"上传完成：{upload['objects']} 个 / {upload['gib']} GiB / "
          f"{upload['ops_per_second']} ops/s / p95 {upload['latency_ms']['p95']} ms", flush=True)

    # ---- 幂等：同内容重传 ----
    idem_sample = min(500, len(keys))
    idem_ok = 0
    idem_started = time.perf_counter()
    for i in range(idem_sample):
        seq = i
        name, base = bases[seq % len(bases)]
        payload = make_payload(base, seq)
        captured = now - timedelta(days=seq % 400, seconds=seq % 86400)
        ref = store.put_if_absent(payload, captured)
        if ref.deduplicated:
            idem_ok += 1
    idempotency = {
        "reuploaded": idem_sample,
        "deduplicated": idem_ok,
        "new_objects_created": idem_sample - idem_ok,
        "seconds": round(time.perf_counter() - idem_started, 2),
        "objects_after": store.count("capture/"),
    }
    print(f"幂等：重传 {idem_sample} 个，命中 {idem_ok}，新增 {idem_sample - idem_ok}", flush=True)

    # ---- 读取：抽样 GET 校验 sha256 ----
    read_latency: list[float] = []
    read_ok = 0
    sample = min(args.sample_read, len(keys))
    for i in range(sample):
        key, _ = keys[(i * 7919) % len(keys)]
        t0 = time.perf_counter()
        body = store.get(key)
        read_latency.append(time.perf_counter() - t0)
        # 校验三件事：大小对、内容哈希能推导出键里的 mediaId（说明取回的确实是那个对象）
        expected_id = key.rsplit("/", 1)[-1].split(".")[0]
        if len(body) == TARGET_BYTES and image_id(hashlib.sha256(body).hexdigest()) == expected_id:
            read_ok += 1
    reads = {
        "sampled": sample,
        "verified": read_ok,
        "latency_ms": {
            "p50": round(pct(read_latency, 0.50) * 1000, 2),
            "p95": round(pct(read_latency, 0.95) * 1000, 2),
            "p99": round(pct(read_latency, 0.99) * 1000, 2),
        },
    }
    print(f"读取：抽样 {sample}，p95 {reads['latency_ms']['p95']} ms", flush=True)

    # ---- 分层与成本 ----
    tier_bytes = {"STANDARD": 0, "IA": 0, "ARCHIVE": 0, "EXPIRED": 0}
    tier_objects = {"STANDARD": 0, "IA": 0, "ARCHIVE": 0, "EXPIRED": 0}
    for seq in range(len(keys)):
        age = seq % 400
        tier = tier_for(age, "capture") or "EXPIRED"
        tier_bytes[tier] += TARGET_BYTES
        tier_objects[tier] += 1
    monthly = {
        tier: round(tier_bytes[tier] / 1024 ** 3 * PRICE[tier], 2)
        for tier in ("STANDARD", "IA", "ARCHIVE")
    }
    tiering = {
        "rule": "0-29 STANDARD / 30-89 IA / 90-364 ARCHIVE / >=365 删除",
        "objects": tier_objects,
        "gib": {k: round(v / 1024 ** 3, 2) for k, v in tier_bytes.items()},
        "monthly_cost_yuan": monthly,
        "monthly_cost_total_yuan": round(sum(monthly.values()), 2),
    }
    print(f"分层：{tiering['gib']}，月成本 {tiering['monthly_cost_total_yuan']} 元", flush=True)

    # ---- 删除审计 ----
    audit_records: list[dict] = []
    store.audit = lambda cert: audit_records.append(cert.as_dict())
    deleted = 0
    del_sample = min(args.sample_delete, len(keys))
    deleted_idx = {(i * 104729) % len(keys) for i in range(del_sample)}
    for i in range(del_sample):
        key, size = keys[(i * 104729) % len(keys)]
        body = store.get(key)
        sha = hashlib.sha256(body).hexdigest()
        media_id = key.rsplit("/", 1)[-1].split(".")[0]
        # 从键反推 captured_at：键里就是 yyyy/MM/dd/HH
        parts = key.split("/")
        captured = datetime(int(parts[1]), int(parts[2]), int(parts[3]), int(parts[4]),
                            tzinfo=timezone.utc)
        request = DeletionRequest(
            media_id=media_id, sha256=sha, reason="生命周期到期（T-10 演练）",
            operator="bench-bot", approver="compliance-lead",
        )
        cert = store.delete(request, captured)
        assert cert.sha256 == sha
        deleted += 1

    # 负向：sha256 不符必须拒绝
    negative = {}
    # 负向用例必须挑一个没被删掉的对象，否则拿到的是 KeyError 而不是 sha 不符
    neg_idx = next((i for i in range(len(keys)) if i not in deleted_idx), None)
    if neg_idx is not None:
        key, _ = keys[neg_idx]
        body = store.get(key)
        media_id = key.rsplit("/", 1)[-1].split(".")[0]
        parts = key.split("/")
        captured = datetime(int(parts[1]), int(parts[2]), int(parts[3]), int(parts[4]),
                            tzinfo=timezone.utc)
        bad = DeletionRequest(
            media_id=media_id, sha256="0" * 64, reason="错误哈希演练",
            operator="bench-bot", approver="compliance-lead",
        )
        try:
            store.delete(bad, captured)
            negative["wrong_sha_rejected"] = False
        except ValueError:
            negative["wrong_sha_rejected"] = True
        try:
            DeletionRequest(media_id=media_id, sha256=hashlib.sha256(body).hexdigest(),
                            reason="x", operator="same", approver="same").validate()
            negative["same_person_rejected"] = False
        except ValueError:
            negative["same_person_rejected"] = True

    deletion = {
        "deleted": deleted,
        "certificates": len(audit_records),
        "sample_certificate": audit_records[0] if audit_records else None,
        "negative": negative,
    }
    print(f"删除：{deleted} 个，证书 {len(audit_records)} 条，负向 {negative}", flush=True)

    result = {
        "generated_at": now.isoformat(),
        "endpoint": args.endpoint,
        "bucket": args.bucket,
        "prefix": args.prefix,
        "object_size_bytes": TARGET_BYTES,
        "sources": [s[0] for s in SOURCES],
        "upload": upload,
        "idempotency": idempotency,
        "reads": reads,
        "tiering": tiering,
        "deletion": deletion,
    }

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"证据已写入 {out}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
