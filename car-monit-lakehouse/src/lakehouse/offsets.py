"""位点：存在 Iceberg 快照里，而不是只存在 Kafka 里。

为什么要把 offset 写进快照 summary：
- Kafka 的 `__consumer_offsets` 只能证明"消费到哪"，不能证明"这批数据进了湖"。
  先提交位点再写湖会丢数，先写湖再提交位点会重放——重放可以靠去重吸收，丢数不行。
- 把位点绑在快照上，重启时可以从**表的当前快照**恢复消费位置，
  即使 consumer group 位点被重置（换 group、误删 topic、灾备重建）也不会重复灌历史。

语义：存的是 **next offset**（下一条要读的位置），不是最后一条的 offset。
"""

from __future__ import annotations

import json
from typing import Any, Iterable, Mapping

from pyiceberg.table import Snapshot, Table

SUMMARY_KEY = "lakehouse.kafka.offsets"
BATCH_KEY = "lakehouse.batch_id"

OffsetKey = tuple[str, int]


def encode_offsets(offsets: Mapping[OffsetKey, int]) -> str:
    """`{(topic, partition): next_offset}` → 稳定 JSON（键排序，便于比对）。"""

    grouped: dict[str, dict[str, int]] = {}
    for (topic, partition), offset in sorted(offsets.items()):
        grouped.setdefault(topic, {})[str(partition)] = int(offset)
    return json.dumps(grouped, sort_keys=True, separators=(",", ":"))


def decode_offsets(text: str | None) -> dict[OffsetKey, int]:
    if not text:
        return {}
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        return {}
    result: dict[OffsetKey, int] = {}
    for topic, partitions in (data or {}).items():
        if not isinstance(partitions, dict):
            continue
        for partition, offset in partitions.items():
            try:
                result[(str(topic), int(partition))] = int(offset)
            except (TypeError, ValueError):
                continue
    return result


def _summary(snapshot: Snapshot) -> dict[str, str]:
    summary = getattr(snapshot, "summary", None)
    if summary is None:
        return {}
    props = getattr(summary, "additional_properties", None)
    return dict(props or {})


def offsets_from_snapshot(snapshot: Snapshot) -> dict[OffsetKey, int]:
    return decode_offsets(_summary(snapshot).get(SUMMARY_KEY))


def offsets_from_table(table: Table, *, max_snapshots: int = 50) -> dict[OffsetKey, int]:
    """从最近的快照往回找，返回第一个带位点的快照里的位点。

    不是所有快照都带位点：维护作业（compaction/expire）产生的快照没有。
    """

    snapshots = table.snapshots()
    for snapshot in reversed(snapshots[-max_snapshots:]):
        found = offsets_from_snapshot(snapshot)
        if found:
            return found
    return {}


def batch_ids(table: Table, *, limit: int = 200) -> set[str]:
    result: set[str] = set()
    for snapshot in table.snapshots()[-limit:]:
        batch_id = _summary(snapshot).get(BATCH_KEY)
        if batch_id:
            result.add(batch_id)
    return result


def latest_batch(table: Table) -> dict[str, Any]:
    snapshots = table.snapshots()
    if not snapshots:
        return {}
    summary = _summary(snapshots[-1])
    return {
        "snapshotId": snapshots[-1].snapshot_id,
        "timestampMs": snapshots[-1].timestamp_ms,
        "operation": str(getattr(snapshots[-1], "operation", "")),
        "batchId": summary.get(BATCH_KEY),
        "rows": summary.get("lakehouse.rows"),
        "offsets": decode_offsets(summary.get(SUMMARY_KEY)),
        "summary": summary,
    }


def merge_offsets(*maps: Mapping[OffsetKey, int]) -> dict[OffsetKey, int]:
    """按 key 取最大值合并（用于恢复时与已提交位点取较优值）。"""

    result: dict[OffsetKey, int] = {}
    for mapping in maps:
        for key, value in mapping.items():
            result[key] = max(result.get(key, -1), int(value))
    return result


def partition_offsets(items: Iterable[tuple[OffsetKey, int]]) -> dict[OffsetKey, int]:
    return {key: int(value) for key, value in items}
