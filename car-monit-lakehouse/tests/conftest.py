"""测试夹具：全部离线，用本地 SqlCatalog + 文件仓库，不需要 Kafka/MinIO/Spark。"""

from __future__ import annotations

import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable

import pytest

from lakehouse import jcs
from lakehouse.catalog import build_catalog
from lakehouse.config import Config
from lakehouse.crypto import PlateTokenizer, PayloadProtector
from lakehouse.dedupe import DedupeCache
from lakehouse.dlq import JsonlDeadLetter
from lakehouse.envelope import ContractValidator
from lakehouse.metrics import Metrics
from lakehouse.pipeline import IngestPipeline
from lakehouse.registry import load_registry
from lakehouse.schema import ensure_table
from lakehouse.sources import ReplaySource
from lakehouse.message import Message
from lakehouse.writer import BronzeWriter

REPO_ROOT = Path(__file__).resolve().parents[2]
EXAMPLE = REPO_ROOT / "contracts/unified-platform/examples/HUAWEI_IOTDA.GantryCapture.json"
FIXED_NOW = datetime(2026, 12, 11, 4, 0, 0)


def make_cfg(tmp_path: Path, **overrides: Any) -> Config:
    cfg = Config.load(
        {
            "LAKEHOUSE_ENV": "dev",
            "LAKEHOUSE_CATALOG_TYPE": "sql",
            "LAKEHOUSE_CATALOG_URI": f"sqlite:///{tmp_path}/catalog.db",
            "LAKEHOUSE_WAREHOUSE": f"file://{tmp_path}/warehouse",
            "LAKEHOUSE_PAYLOAD_MODE": "gzip",
            "LAKEHOUSE_PLATE_HMAC_KEYS": '{"v1":"test-plate-key-0123456789abcdef"}',
            "LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY": "v1",
            "LAKEHOUSE_API_TOKEN": "t" * 40,
            "LAKEHOUSE_DLQ_PATH": f"{tmp_path}/dlq.jsonl",
            "LAKEHOUSE_STATE_DIR": f"{tmp_path}/state",
            "LAKEHOUSE_FLUSH_ROWS": "5",
            "LAKEHOUSE_LOG_LEVEL": "WARNING",
            "LAKEHOUSE_LOG_FORMAT": "text",
        }
    )
    if overrides:
        cfg = cfg.with_overrides(**overrides)
    return cfg


@pytest.fixture()
def cfg(tmp_path: Path) -> Config:
    return make_cfg(tmp_path)


@pytest.fixture()
def table(cfg: Config):
    return ensure_table(build_catalog(cfg), cfg)


@pytest.fixture()
def metrics() -> Metrics:
    return Metrics()


@pytest.fixture()
def registry():
    return load_registry()


@pytest.fixture()
def validator(registry) -> ContractValidator:
    return ContractValidator(registry=registry)


def base_event(**overrides: Any) -> dict[str, Any]:
    """从 golden 样本出发，保证结构合法；改字段后重算 payloadHash。"""

    event = json.loads(EXAMPLE.read_text(encoding="utf-8"))
    event.pop("_note", None)
    event.update(overrides)
    payload = event.get("payload") or {}
    event["payloadHash"] = jcs.payload_hash(
        {
            "sourceSystem": event["sourceSystem"],
            "sourceEventType": event["sourceEventType"],
            "sourceKey": event["sourceKey"],
            "operation": event["operation"],
            "payload": payload,
        }
    )
    return event


def make_message(
    event: dict[str, Any] | str | bytes,
    *,
    topic: str = "traffic.raw.v1",
    partition: int = 0,
    offset: int = 0,
) -> Message:
    if isinstance(event, (str, bytes)):
        value = event.encode("utf-8") if isinstance(event, str) else event
    else:
        value = json.dumps(event, ensure_ascii=False).encode("utf-8")
    return Message(topic=topic, partition=partition, offset=offset, value=value)


def build_pipeline(
    cfg: Config,
    table: Any,
    messages: Iterable[Message],
    *,
    metrics: Metrics | None = None,
    clock=FIXED_NOW,
    dedupe: DedupeCache | None = None,
    dlq=None,
) -> tuple[IngestPipeline, ReplaySource]:
    source = ReplaySource(messages)
    metrics = metrics or Metrics()
    pipeline = IngestPipeline(
        cfg,
        source=source,
        writer=BronzeWriter(table, cfg.writer, metrics=metrics),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
        dedupe=dedupe if dedupe is not None else DedupeCache(),
        dlq=dlq if dlq is not None else JsonlDeadLetter(cfg.dlq_path),
        metrics=metrics,
        protector=PayloadProtector.from_config(cfg.crypto),
        tokenizer=PlateTokenizer.from_config(cfg.crypto),
        clock=lambda: clock,
    )
    return pipeline, source


def rows(table: Any) -> list[dict[str, Any]]:
    return table.scan().to_arrow().to_pylist()


def read_dlq(path: str | Path) -> list[dict[str, Any]]:
    p = Path(path)
    if not p.exists():
        return []
    return [json.loads(line) for line in p.read_text(encoding="utf-8").splitlines() if line]


def now_utc() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)
