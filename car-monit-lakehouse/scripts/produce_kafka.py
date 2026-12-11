#!/usr/bin/env python3
"""把 JSONL 样本灌进 Kafka（本地联调 / 死信重放）。

    python scripts/produce_kafka.py --file /tmp/sample.jsonl --bootstrap localhost:9092
    python scripts/produce_kafka.py --file dlq.jsonl --from-dlq --topic traffic.raw.v1

`--from-dlq` 会从死信记录里还原原始字节（base64）重新投递，用于修复上游后补数。
"""

from __future__ import annotations

import argparse
import base64
import json
import sys
import time
from pathlib import Path


def load_records(path: Path, from_dlq: bool) -> list[tuple[bytes | None, bytes]]:
    out: list[tuple[bytes | None, bytes]] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        record = json.loads(line)
        if from_dlq:
            raw = base64.b64decode(record["rawB64"])
            key = (record.get("key") or "").encode("utf-8") or None
        else:
            value = record.get("value", record)
            raw = value.encode("utf-8") if isinstance(value, str) else json.dumps(value, ensure_ascii=False).encode("utf-8")
            key = (record.get("key") or "").encode("utf-8") or None
            if key is None:
                payload = (record.get("value") or {}).get("payload") or {}
                plate = (record.get("value") or {}).get("plateGroupKey")
                if plate:
                    key = str(plate).encode("utf-8")
        out.append((key, raw))
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", required=True)
    parser.add_argument("--bootstrap", default="localhost:9092")
    parser.add_argument("--topic", default="traffic.raw.v1")
    parser.add_argument("--rate", type=float, default=0, help="每秒条数，0 表示不限速")
    parser.add_argument("--from-dlq", action="store_true")
    args = parser.parse_args()

    from confluent_kafka import Producer

    producer = Producer({"bootstrap.servers": args.bootstrap, "enable.idempotence": True, "acks": "all"})
    records = load_records(Path(args.file), args.from_dlq)
    delivered = 0
    errors: list[str] = []

    def on_delivery(err, _msg):  # noqa: ANN001
        nonlocal delivered
        if err is not None:
            errors.append(str(err))
        else:
            delivered += 1

    started = time.time()
    for index, (key, value) in enumerate(records, 1):
        producer.produce(args.topic, key=key, value=value, callback=on_delivery)
        producer.poll(0)
        if args.rate > 0:
            target = started + index / args.rate
            sleep = target - time.time()
            if sleep > 0:
                time.sleep(sleep)
    producer.flush(30)
    print(
        json.dumps(
            {
                "topic": args.topic,
                "records": len(records),
                "delivered": delivered,
                "errors": errors[:5],
                "elapsedS": round(time.time() - started, 2),
            },
            ensure_ascii=False,
        )
    )
    return 0 if not errors else 1


if __name__ == "__main__":
    sys.exit(main())
