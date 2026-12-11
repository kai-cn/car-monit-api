#!/usr/bin/env python3
"""吞吐基线：本机跑一遍 采集→校验→写 Iceberg 的端到端速率。

用途是**建立数量级**与回归基线，不是替代压测：
本地 sqlite catalog + 本地磁盘，提交延迟远低于对象存储；真实环境请按
07 容量模型做 T12 压测矩阵。

    python scripts/bench.py --events 20000 --batch 20000
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from lakehouse import jcs  # noqa: E402
from lakehouse.catalog import build_catalog  # noqa: E402
from lakehouse.config import Config  # noqa: E402
from lakehouse.crypto import PlateTokenizer, PayloadProtector  # noqa: E402
from lakehouse.dedupe import DedupeCache  # noqa: E402
from lakehouse.dlq import NullDeadLetter  # noqa: E402
from lakehouse.envelope import ContractValidator  # noqa: E402
from lakehouse.message import Message  # noqa: E402
from lakehouse.metrics import Metrics  # noqa: E402
from lakehouse.pipeline import IngestPipeline  # noqa: E402
from lakehouse.registry import load_registry  # noqa: E402
from lakehouse.schema import ensure_table  # noqa: E402
from lakehouse.sources import ReplaySource  # noqa: E402
from lakehouse.writer import BronzeWriter  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
EXAMPLE = REPO / "contracts/unified-platform/examples/HUAWEI_IOTDA.GantryCapture.json"


def make_events(count: int) -> list[Message]:
    base = json.loads(EXAMPLE.read_text(encoding="utf-8"))
    base.pop("_note", None)
    messages: list[Message] = []
    for index in range(count):
        event = json.loads(json.dumps(base))
        event["eventId"] = f"IOTDA:GantryCapture:bench-{index}"
        event["sourceKey"] = f"bench-{index}"
        event["payload"]["big_id"] = f"bench-{index}"
        event["payload"]["datauuid"] = f"bench-{index}"
        event["payloadHash"] = jcs.payload_hash(
            {
                "sourceSystem": event["sourceSystem"],
                "sourceEventType": event["sourceEventType"],
                "sourceKey": event["sourceKey"],
                "operation": event["operation"],
                "payload": event["payload"],
            }
        )
        messages.append(
            Message(
                topic="traffic.raw.v1",
                partition=index % 6,
                offset=index // 6,
                value=json.dumps(event, ensure_ascii=False).encode("utf-8"),
            )
        )
    return messages


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--events", type=int, default=20000)
    parser.add_argument("--batch", type=int, default=20000)
    args = parser.parse_args()

    work = Path(tempfile.mkdtemp(prefix="lakehouse-bench-"))
    cfg = Config.load(
        {
            "LAKEHOUSE_ENV": "dev",
            "LAKEHOUSE_CATALOG_TYPE": "sql",
            "LAKEHOUSE_CATALOG_URI": f"sqlite:///{work}/catalog.db",
            "LAKEHOUSE_WAREHOUSE": f"file://{work}/warehouse",
            "LAKEHOUSE_PAYLOAD_MODE": "aesgcm",
            "LAKEHOUSE_AES_KEYS": '{"v1":"hex:000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"}',
            "LAKEHOUSE_AES_ACTIVE_KEY": "v1",
            "LAKEHOUSE_PLATE_HMAC_KEYS": '{"v1":"hex:0f0e0d0c0b0a09080706050403020100"}',
            "LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY": "v1",
            "LAKEHOUSE_FLUSH_ROWS": str(args.batch),
            "LAKEHOUSE_LOG_LEVEL": "ERROR",
        }
    )
    table = ensure_table(build_catalog(cfg), cfg)
    messages = make_events(args.events)
    bytes_total = sum(len(m.value) for m in messages)

    pipeline = IngestPipeline(
        cfg,
        source=ReplaySource(messages),
        writer=BronzeWriter(table, cfg.writer),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
        dedupe=DedupeCache(max_entries=max(args.events, 1000)),
        dlq=NullDeadLetter(),
        metrics=Metrics(),
        protector=PayloadProtector.from_config(cfg.crypto),
        tokenizer=PlateTokenizer.from_config(cfg.crypto),
    )

    started = time.perf_counter()
    stats = pipeline.run(max_batches=10_000, idle_timeout_s=0.5)
    elapsed = time.perf_counter() - started
    rows = table.scan().to_arrow().num_rows

    print(
        json.dumps(
            {
                "events": args.events,
                "rowsInTable": rows,
                "written": stats.written,
                "invalid": stats.invalid,
                "batches": stats.batches,
                "elapsedS": round(elapsed, 3),
                "eventsPerSecond": round(stats.written / elapsed, 1),
                "inputMBPerSecond": round(bytes_total / elapsed / 1e6, 2),
                "workdir": str(work),
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
