"""采集主循环：端到端（回放源）、死信隔离、位点提交时机、去重回填。"""

from __future__ import annotations

import base64
import json
from datetime import datetime

import pytest
from pyiceberg.exceptions import CommitFailedException
from pyiceberg.table import Table

from lakehouse.config import WriterConfig
from lakehouse.dedupe import DedupeCache
from lakehouse.pipeline import IngestPipeline, seed_dedupe
from lakehouse.writer import BronzeWriter, WriteFailed

from .conftest import (
    base_event,
    build_pipeline,
    make_message,
    read_dlq,
    rows,
)


class TestHappyPath:
    def test_three_events_written(self, cfg, table, metrics) -> None:
        messages = [make_message(base_event(), offset=i) for i in range(3)]
        pipeline, source = build_pipeline(cfg, table, messages, metrics=metrics)
        stats = pipeline.run(max_batches=5, idle_timeout_s=0.2)

        assert stats.written == 3
        assert stats.invalid == 0
        assert source.committed == {("traffic.raw.v1", 0): 3}
        assert len(rows(table)) == 3
        assert read_dlq(cfg.dlq_path) == []

    def test_flush_happens_without_waiting_interval(self, cfg, table) -> None:
        """一次 poll 拿到的行超过 flush_rows 就立刻提交，不等 30s 间隔。"""

        messages = [make_message(base_event(), offset=i) for i in range(7)]
        pipeline, _ = build_pipeline(cfg, table, messages)  # flush_rows=5
        stats = pipeline.run(max_batches=10, idle_timeout_s=0.2)
        assert stats.written == 7
        assert stats.batches == 1
        assert len(rows(table)) == 7

    def test_rows_carry_kafka_position(self, cfg, table) -> None:
        pipeline, _ = build_pipeline(cfg, table, [make_message(base_event(), offset=42)])
        pipeline.run(max_batches=5, idle_timeout_s=0.2)
        row = rows(table)[0]
        assert row["kafka_offset"] == 42
        assert row["raw_ref"] == "bronze://traffic.raw.v1/0/42"


class TestDuplicates:
    def test_replay_marks_duplicate(self, cfg, table) -> None:
        dedupe = DedupeCache()
        messages = [make_message(base_event(), offset=i) for i in range(3)]

        first, _ = build_pipeline(cfg, table, messages, dedupe=dedupe)
        first.run(max_batches=5, idle_timeout_s=0.2)

        second, _ = build_pipeline(cfg, table, messages, dedupe=dedupe)
        stats = second.run(max_batches=5, idle_timeout_s=0.2)

        assert stats.duplicates == 3
        all_rows = rows(table)
        assert len(all_rows) == 6
        duplicates = [r for r in all_rows if r["is_duplicate"]]
        assert len(duplicates) == 3
        first_ids = {r["ingest_id"] for r in all_rows if not r["is_duplicate"]}
        assert {r["duplicate_of"] for r in duplicates} == first_ids

    def test_seed_from_table_prevents_remark(self, cfg, table) -> None:
        messages = [make_message(base_event(), offset=i) for i in range(2)]
        pipeline, _ = build_pipeline(cfg, table, messages)
        pipeline.run(max_batches=5, idle_timeout_s=0.2)

        cache = DedupeCache()
        # 必须显式传 now：seed_dedupe 默认取 datetime.now()，而 golden 样本的
        # event_time 是固定的 2026-12-11。不传的话这条测试只在"当天正好落在
        # 样本后 2 天内"时通过，隔两天就变成 0 行——一条会自己过期的测试。
        seeded = seed_dedupe(table, cache, days=2, now=datetime(2026, 12, 12, 3, 0))
        assert seeded == 2

        again, _ = build_pipeline(cfg, table, messages, dedupe=cache)
        stats = again.run(max_batches=5, idle_timeout_s=0.2)
        assert stats.duplicates == 2


class TestDeadLetter:
    def test_invalid_only_batch_commits_offsets_immediately_after_dlq_persistence(self, cfg, table) -> None:
        pipeline, source = build_pipeline(cfg, table, [make_message("not-json", offset=9)])
        pipeline._ingest([make_message("not-json", offset=9)])  # noqa: SLF001

        assert pipeline.stats.invalid == 1
        assert pipeline.stats.written == 0
        assert source.committed == {("traffic.raw.v1", 0): 10}
        assert len(rows(table)) == 0
        assert len(read_dlq(cfg.dlq_path)) == 1

    def test_bad_json_does_not_block_batch(self, cfg, table) -> None:
        messages = [
            make_message("not-json", offset=0),
            make_message(base_event(), offset=1),
        ]
        pipeline, source = build_pipeline(cfg, table, messages)
        stats = pipeline.run(max_batches=5, idle_timeout_s=0.2)

        assert stats.written == 1
        assert stats.invalid == 1
        assert source.committed == {("traffic.raw.v1", 0): 2}, "坏消息也要推进位点"
        records = read_dlq(cfg.dlq_path)
        assert records[0]["code"] == "E001"
        assert records[0]["rawPreview"] is None
        assert "key" not in records[0]
        protected = base64.b64decode(records[0]["rawB64"])
        decoded = json.loads(pipeline.protector.unprotect(protected))
        assert base64.b64decode(decoded["rawB64"]) == b"not-json"

    def test_hash_mismatch_rejected(self, cfg, table) -> None:
        event = base_event()
        event["payloadHash"] = "sha256:" + "0" * 64
        pipeline, _ = build_pipeline(cfg, table, [make_message(event)])
        stats = pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert stats.written == 0
        assert read_dlq(cfg.dlq_path)[0]["code"] == "DQ-003"

    def test_operation_not_supported_by_contract_rejected(self, cfg, table) -> None:
        """GantryCapture 只支持 INSERT/UPDATE，DELETE 在契约层就被拒。"""

        from lakehouse import jcs

        event = base_event(operation="DELETE")
        event["payload"] = {}
        event["payloadHash"] = jcs.payload_hash(
            {
                "sourceSystem": event["sourceSystem"],
                "sourceEventType": event["sourceEventType"],
                "sourceKey": event["sourceKey"],
                "operation": "DELETE",
                "payload": {},
            }
        )
        pipeline, _ = build_pipeline(cfg, table, [make_message(event)])
        pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert read_dlq(cfg.dlq_path)[0]["code"] == "E001"

    def test_dq002_catches_registry_drift(self, cfg) -> None:
        """契约与注册表漂移时（schema 放行了注册表没声明的操作），DQ 兜底。"""

        import dataclasses

        from lakehouse.dq import DataQuality
        from lakehouse.envelope import build_envelope
        from lakehouse.registry import load_registry

        env = build_envelope(base_event(operation="UPDATE"))
        source = dataclasses.replace(
            load_registry().require(env.source_system, env.source_event_type),
            supported_operations=("INSERT",),
        )
        violations = DataQuality(cfg.limits).check(
            env, make_message(base_event()), source, now=__import__("datetime").datetime(2026, 12, 11, 4)
        )
        assert [v.rule for v in violations if v.blocking] == ["DQ-002"]

    def test_future_event_rejected(self, cfg, table) -> None:
        event = base_event(eventTime="2030-01-01T00:00:00.000Z")
        pipeline, _ = build_pipeline(cfg, table, [make_message(event)])
        pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert read_dlq(cfg.dlq_path)[0]["code"] == "DQ-004"

    def test_unknown_source_rejected(self, cfg, table) -> None:
        event = base_event(sourceSystem="GHOST", sourceEventType="Nope")
        pipeline, _ = build_pipeline(cfg, table, [make_message(event)])
        pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert read_dlq(cfg.dlq_path)[0]["code"] == "E001"


class TestFailureSemantics:
    def test_dlq_failure_does_not_commit_rejected_message_offset(self, cfg, table) -> None:
        class FailingDeadLetter:
            def write(self, record):  # noqa: ANN001
                raise OSError("DLQ unavailable")

            def close(self) -> None:
                pass

        message = make_message("not-json", offset=7)
        pipeline, source = build_pipeline(cfg, table, [message], dlq=FailingDeadLetter())
        with pytest.raises(OSError, match="DLQ unavailable"):
            pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert source.commits == 0, "DLQ 持久化失败时绝不能提交源位点"
        assert len(rows(table)) == 0

    def test_multidlq_propagates_any_sink_failure(self) -> None:
        from lakehouse.dlq import MultiDeadLetter

        class GoodSink:
            def write(self, record):  # noqa: ANN001
                return None

            def close(self) -> None:
                return None

        class FailingSink(GoodSink):
            def write(self, record):  # noqa: ANN001
                raise OSError("sink failed")

        sink = MultiDeadLetter(GoodSink(), FailingSink())
        with pytest.raises(OSError, match="sink failed"):
            sink.write({"topic": "traffic.raw.v1", "partition": 0, "offset": 1})

    def test_kafka_dlq_init_failure_does_not_fallback_to_file(self, tmp_path, monkeypatch) -> None:
        import sys
        from types import SimpleNamespace

        from lakehouse.dlq import from_env

        class BrokenProducer:
            def __init__(self, _config):
                raise OSError("broker config invalid")

        monkeypatch.setitem(sys.modules, "confluent_kafka", SimpleNamespace(Producer=BrokenProducer))
        with pytest.raises(RuntimeError, match="拒绝降级"):
            from_env(str(tmp_path / "dlq.jsonl"), "traffic.dlq.v1", "localhost:9092")

    def test_no_dlq_destination_is_configuration_error(self) -> None:
        from lakehouse.dlq import from_env

        with pytest.raises(RuntimeError, match="未配置可靠的 DLQ"):
            from_env("", "", "localhost:9092")

    def test_write_failure_does_not_commit_offsets(self, cfg, table, monkeypatch) -> None:
        def always_conflict(self, df, snapshot_properties=None, branch="main"):  # noqa: ANN001
            raise CommitFailedException("down")

        monkeypatch.setattr(Table, "append", always_conflict)
        pipeline, source = build_pipeline(cfg, table, [make_message(base_event())])
        pipeline.writer = BronzeWriter(
            table, WriterConfig(max_retries=2, retry_backoff_s=0), sleep=lambda _s: None
        )
        with pytest.raises(WriteFailed):
            pipeline.run(max_batches=5, idle_timeout_s=0.2)
        assert source.commits == 0, "写湖失败绝不能提交位点"
        assert len(rows(table)) == 0

    def test_buffer_survives_failed_flush(self, cfg, table, monkeypatch) -> None:
        pipeline, _ = build_pipeline(cfg, table, [make_message(base_event())])
        pipeline._ingest([make_message(base_event())])  # noqa: SLF001
        assert len(pipeline.buffer) == 1

        def boom(*args, **kwargs):  # noqa: ANN002, ANN003
            raise WriteFailed("boom")

        monkeypatch.setattr(pipeline.writer, "write", boom)
        with pytest.raises(WriteFailed):
            pipeline.flush()
        assert len(pipeline.buffer) == 1, "失败后行要放回缓冲区，不能丢"
