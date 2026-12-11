"""来源适配：ReplaySource 行为、KafkaSource 的 rebalance 位点应用。"""

from __future__ import annotations

import json

import pytest

from lakehouse.config import KafkaConfig
from lakehouse.message import Message
from lakehouse.sources import KafkaSource, ReplaySource


class TestReplaySource:
    def _messages(self) -> list[Message]:
        return [
            Message("t", 0, 0, b"a"),
            Message("t", 0, 1, b"b"),
            Message("t", 1, 0, b"c"),
        ]

    def test_poll_batches(self) -> None:
        source = ReplaySource(self._messages())
        first = source.poll(2, 0)
        assert [m.offset for m in first] == [0, 1]
        second = source.poll(2, 0)
        assert [m.offset for m in second] == [0]
        assert second[0].partition == 1

    def test_exhausted_returns_empty(self) -> None:
        source = ReplaySource(self._messages())
        source.poll(10, 0)
        assert source.poll(10, 0) == []

    def test_commit_recorded(self) -> None:
        source = ReplaySource(self._messages())
        source.poll(10, 0)
        source.commit({("t", 0): 2})
        assert source.committed == {("t", 0): 2}
        assert source.commits == 1

    def test_seek_replays(self) -> None:
        source = ReplaySource(self._messages())
        source.poll(10, 0)
        source.seek({("t", 0): 1})
        assert [m.offset for m in source.poll(10, 0)] == [1]

    def test_end_offsets(self) -> None:
        source = ReplaySource(self._messages())
        assert source.end_offsets() == {("t", 0): 2, ("t", 1): 1}

    def test_from_jsonl_assigns_offsets(self, tmp_path) -> None:
        path = tmp_path / "events.jsonl"
        path.write_text(
            "\n".join(
                [
                    json.dumps({"value": {"a": 1}}),
                    json.dumps({"value": {"a": 2}}),
                    json.dumps({"topic": "other", "partition": 1, "offset": 7, "value": {"a": 3}}),
                ]
            ),
            encoding="utf-8",
        )
        source = ReplaySource.from_jsonl(path)
        messages = source.poll(10, 0)
        assert [(m.topic, m.partition, m.offset) for m in messages] == [
            ("other", 1, 7),
            ("traffic.raw.v1", 0, 0),
            ("traffic.raw.v1", 0, 1),
        ]


class _StubConsumer:
    def __init__(self) -> None:
        self.incremental: list[list] = []
        self.assigned: list[list] = []
        self.seeked: list = []

    def incremental_assign(self, partitions):  # noqa: ANN001
        self.incremental.append(list(partitions))

    def incremental_unassign(self, partitions):  # noqa: ANN001
        pass

    def assign(self, partitions):  # noqa: ANN001
        self.assigned.append(list(partitions))

    def unassign(self) -> None:
        pass

    def seek(self, tp):  # noqa: ANN001
        self.seeked.append((tp.topic, tp.partition, tp.offset))

    def assignment(self):
        return []


class _TP:
    def __init__(self, topic: str, partition: int, offset: int = -1001) -> None:
        self.topic = topic
        self.partition = partition
        self.offset = offset


def _kafka_source(cooperative: bool = True) -> KafkaSource:
    """绕过 __init__（不连 broker），只测 rebalance 回调逻辑。"""

    source = object.__new__(KafkaSource)
    source.cfg = KafkaConfig()
    source.topics = ["traffic.raw.v1"]
    source._pending_seek = {}  # noqa: SLF001
    source._cooperative = cooperative  # noqa: SLF001
    source._consumer = _StubConsumer()  # noqa: SLF001
    return source


class TestKafkaRebalance:
    def test_applies_recovered_offsets_on_assign(self) -> None:
        source = _kafka_source()
        source._pending_seek = {("traffic.raw.v1", 0): 101}  # noqa: SLF001
        partitions = [_TP("traffic.raw.v1", 0), _TP("traffic.raw.v1", 1)]
        source._on_assign(source._consumer, partitions)  # noqa: SLF001

        assert partitions[0].offset == 101, "恢复位点必须写进分配结果"
        assert partitions[1].offset == -1001, "没有恢复位点的分区保持默认"
        assert source._pending_seek == {}  # noqa: SLF001

    def test_cooperative_uses_incremental_assign(self) -> None:
        source = _kafka_source(cooperative=True)
        source._on_assign(source._consumer, [_TP("t", 0)])  # noqa: SLF001
        assert len(source._consumer.incremental) == 1  # noqa: SLF001
        assert source._consumer.assigned == []  # noqa: SLF001

    def test_eager_uses_assign(self) -> None:
        source = _kafka_source(cooperative=False)
        source._on_assign(source._consumer, [_TP("t", 0)])  # noqa: SLF001
        assert len(source._consumer.assigned) == 1  # noqa: SLF001
        assert source._consumer.incremental == []  # noqa: SLF001
