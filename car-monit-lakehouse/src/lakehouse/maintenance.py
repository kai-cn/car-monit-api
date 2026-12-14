"""表维护：快照过期、孤儿文件、小文件合并。

一个原则贯穿全部：**默认 dry-run，执行要显式 `--execute`**，且执行前把计划打印成
可审计的 JSON。维护作业是最容易"顺手删掉生产数据"的地方，不能靠自觉。

各项的安全边界：

| 动作 | 并发安全 | 说明 |
|---|---|---|
| 快照过期 | 安全 | 只删元数据与不再被引用的文件，Iceberg 保证 |
| 孤儿文件清理 | 需谨慎 | 只删"超过最小年龄且不被任何保留快照引用"的文件 |
| 小文件合并 | **不安全** | `overwrite` 会重写整个分区，必须停写或独占窗口 |

合并用 `overwrite` 而不是逐文件重写，是因为 PyIceberg 0.12 没有文件级删除 API；
`overwrite` 的语义是"删除匹配谓词的文件 + 写入新文件"，在有并发写入时会连带删掉
别人刚写进同一分区的文件。所以这里强制要求 `exclusive=True`，并在读写前后比对
快照 ID，一旦发现有人并发提交就放弃本次合并。
"""

from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from typing import Any, Iterable

import pyarrow as pa
import pyarrow.compute as pc
from pyiceberg.expressions import (
    And,
    GreaterThanOrEqual,
    LessThan,
)
from pyiceberg.table import Table

from . import offsets as offsets_mod
from .catalog import table_name
from .logging import get_logger

log = get_logger("lakehouse.maintenance")


class MaintenanceError(RuntimeError):
    pass


@dataclass
class SnapshotPlan:
    total: int = 0
    expire: list[dict[str, Any]] = field(default_factory=list)
    keep: list[int] = field(default_factory=list)

    def as_dict(self) -> dict[str, Any]:
        return {
            "totalSnapshots": self.total,
            "expireCount": len(self.expire),
            "keepCount": len(self.keep),
            "expire": self.expire[:200],
        }


def plan_snapshots(
    table: Table,
    *,
    older_than_days: int,
    retain_last: int,
    now: datetime | None = None,
) -> SnapshotPlan:
    now = now or datetime.now(timezone.utc)
    cutoff_ms = int((now - timedelta(days=older_than_days)).timestamp() * 1000)
    snapshots = table.snapshots()
    keep_ids = {s.snapshot_id for s in snapshots[-retain_last:]} if retain_last > 0 else set()
    plan = SnapshotPlan(total=len(snapshots), keep=sorted(keep_ids))
    for snapshot in snapshots:
        if snapshot.snapshot_id in keep_ids:
            continue
        if snapshot.timestamp_ms >= cutoff_ms:
            continue
        summary = getattr(snapshot.summary, "additional_properties", {}) or {}
        plan.expire.append(
            {
                "snapshotId": snapshot.snapshot_id,
                "timestampMs": snapshot.timestamp_ms,
                "operation": str(getattr(snapshot, "operation", "")),
                "batchId": summary.get("lakehouse.batch_id"),
            }
        )
    return plan


def expire_snapshots(
    table: Table,
    *,
    older_than_days: int = 30,
    retain_last: int = 5,
    execute: bool = False,
) -> dict[str, Any]:
    plan = plan_snapshots(table, older_than_days=older_than_days, retain_last=retain_last)
    result = plan.as_dict()
    result["executed"] = False
    if not execute or not plan.expire:
        return result
    ids = [item["snapshotId"] for item in plan.expire]
    table.maintenance.expire_snapshots().by_ids(ids).commit()
    result["executed"] = True
    result["expired"] = len(ids)
    log.info("快照已过期", extra={"count": len(ids), "olderThanDays": older_than_days})
    return result


# ----------------------------------------------------------------------
# 孤儿文件
# ----------------------------------------------------------------------
def _fs_for(location: str) -> tuple[Any, str]:
    import fsspec

    fs, path = fsspec.core.url_to_fs(location)
    return fs, path


def referenced_files(table: Table) -> set[str]:
    """当前元数据、所有保留快照的 manifest 与数据文件。"""

    io = table.io
    refs: set[str] = set()
    try:
        refs.add(table.metadata_location)
    except Exception:  # noqa: BLE001 - 某些 catalog 不暴露该属性
        pass
    for entry in getattr(table.metadata, "metadata_log", []) or []:
        refs.add(entry.metadata_file)
    for snapshot in table.snapshots():
        try:
            manifests = snapshot.manifests(io)
        except Exception as exc:  # noqa: BLE001
            log.warning("读取清单失败", extra={"snapshot": snapshot.snapshot_id, "error": str(exc)})
            continue
        for manifest in manifests:
            refs.add(manifest.manifest_path)
            try:
                for entry in manifest.fetch_manifest_entry(io, discard_deleted=True):
                    refs.add(entry.data_file.file_path)
            except Exception as exc:  # noqa: BLE001
                log.warning("读取清单条目失败", extra={"manifest": manifest.manifest_path, "error": str(exc)})
    return refs


def plan_orphans(
    table: Table,
    *,
    min_age_days: int = 7,
    now: datetime | None = None,
    limit: int = 5000,
) -> dict[str, Any]:
    now = now or datetime.now(timezone.utc)
    cutoff = now.timestamp() - min_age_days * 86400
    fs, root = _fs_for(table.location())
    refs = referenced_files(table)
    refs_plain = {_strip_scheme(r) for r in refs}

    orphans: list[dict[str, Any]] = []
    total = 0
    for path, info in fs.find(root, detail=True).items():
        if info.get("type") != "file":
            continue
        total += 1
        if info.get("mtime") is None:
            continue
        mtime = info["mtime"]
        if hasattr(mtime, "timestamp"):
            mtime = mtime.timestamp()
        if mtime > cutoff:
            continue
        if _strip_scheme(path) in refs_plain or path in refs:
            continue
        orphans.append(
            {
                "path": path,
                "sizeBytes": info.get("size"),
                "ageDays": round((now.timestamp() - mtime) / 86400, 2),
            }
        )
        if len(orphans) >= limit:
            break
    return {
        "table": table_name(table),
        "location": table.location(),
        "scannedFiles": total,
        "referencedFiles": len(refs),
        "orphanCount": len(orphans),
        "orphanBytes": sum(int(o.get("sizeBytes") or 0) for o in orphans),
        "minAgeDays": min_age_days,
        "orphans": orphans,
    }


def remove_orphans(
    table: Table,
    *,
    min_age_days: int = 7,
    execute: bool = False,
    limit: int = 5000,
) -> dict[str, Any]:
    plan = plan_orphans(table, min_age_days=min_age_days, limit=limit)
    plan["executed"] = False
    if not execute or not plan["orphans"]:
        return plan
    fs, _ = _fs_for(table.location())
    removed = 0
    for item in plan["orphans"]:
        try:
            fs.rm(item["path"])
            removed += 1
        except Exception as exc:  # noqa: BLE001
            log.warning("删除孤儿文件失败", extra={"path": item["path"], "error": str(exc)})
    plan["executed"] = True
    plan["removed"] = removed
    log.info("孤儿文件已清理", extra={"removed": removed, "minAgeDays": min_age_days})
    return plan


def _strip_scheme(path: str) -> str:
    for prefix in ("file://", "s3://", "s3a://", "gs://", "hdfs://"):
        if path.startswith(prefix):
            return path[len(prefix):]
    return path


# ----------------------------------------------------------------------
# 小文件合并
# ----------------------------------------------------------------------
def compaction_plan(
    table: Table,
    *,
    min_files: int = 4,
    target_bytes: int = 268435456,
) -> dict[str, Any]:
    files = table.inspect.files()
    columns = ["file_path", "partition", "record_count", "file_size_in_bytes", "content"]
    files = files.select([c for c in columns if c in files.column_names])
    groups: dict[str, dict[str, Any]] = {}
    for row in files.to_pylist():
        if row.get("content") not in (0, None):
            continue  # 只处理数据文件
        key = json.dumps(row["partition"], sort_keys=True, default=str)
        group = groups.setdefault(
            key,
            {"partition": row["partition"], "files": 0, "bytes": 0, "records": 0},
        )
        group["files"] += 1
        group["bytes"] += int(row["file_size_in_bytes"] or 0)
        group["records"] += int(row["record_count"] or 0)

    candidates = []
    for key, group in groups.items():
        avg = group["bytes"] / group["files"] if group["files"] else 0
        if group["files"] >= min_files or (avg and avg < target_bytes / 4):
            candidates.append(
                {
                    "partition": group["partition"],
                    "files": group["files"],
                    "bytes": group["bytes"],
                    "records": group["records"],
                    "avgFileBytes": int(avg),
                    "reason": "too_many_files" if group["files"] >= min_files else "small_files",
                }
            )
    candidates.sort(key=lambda c: c["bytes"], reverse=True)
    return {
        "table": table_name(table),
        "partitions": len(groups),
        "candidates": len(candidates),
        "candidateBytes": sum(c["bytes"] for c in candidates),
        "targetBytes": target_bytes,
        "plan": candidates[:200],
    }


def compact_partition(
    table: Table,
    *,
    day: date,
    execute: bool = False,
    exclusive: bool = False,
) -> dict[str, Any]:
    """把某一天分区的文件重写成一批大文件。

    必须独占：`overwrite` 按谓词删文件，会连带删掉并发写入的文件。
    """

    if execute and not exclusive:
        raise MaintenanceError(
            "合并会重写整个分区，必须显式声明独占（--exclusive）并暂停写入"
        )
    start = datetime(day.year, day.month, day.day)
    stop = start + timedelta(days=1)
    predicate = And(GreaterThanOrEqual("event_time", start), LessThan("event_time", stop))

    before_snapshot = table.current_snapshot()
    before_id = before_snapshot.snapshot_id if before_snapshot else None
    arrow = table.scan(row_filter=predicate).to_arrow()
    files_before = len(
        [t for t in table.inspect.files().select(["partition"]).to_pylist()
         if _same_day(t["partition"], day)]
    )
    plan = {
        "day": day.isoformat(),
        "rows": arrow.num_rows,
        "filesBefore": files_before,
        "bytesBefore": int(arrow.nbytes),
        "snapshotBefore": before_id,
        "executed": False,
    }
    if not execute or arrow.num_rows == 0:
        return plan

    current = table.current_snapshot()
    current_id = current.snapshot_id if current else None
    if current_id != before_id:
        raise MaintenanceError(
            f"读取期间表被并发提交（{before_id} → {current_id}），放弃本次合并"
        )

    # compaction 会创建一个新的当前快照。必须把最近一次 Bronze 提交的
    # Kafka checkpoint 与 batch_id 复制到该快照，否则旧 ingest snapshot 被
    # expire_snapshots 清理后，消费者重启将失去恢复位点。
    latest = offsets_mod.latest_batch(table)
    checkpoint = offsets_mod.offsets_from_table(table)
    properties = {
        "lakehouse.maintenance": "compact",
        "lakehouse.day": day.isoformat(),
    }
    if checkpoint:
        properties[offsets_mod.SUMMARY_KEY] = offsets_mod.encode_offsets(checkpoint)
    for key in (offsets_mod.BATCH_KEY, "lakehouse.rows", "lakehouse.duplicates"):
        value = latest.get("summary", {}).get(key)
        if value is not None:
            properties[key] = str(value)
    table.overwrite(
        arrow,
        overwrite_filter=predicate,
        snapshot_properties=properties,
    )
    plan["executed"] = True
    plan["snapshotAfter"] = table.current_snapshot().snapshot_id if table.current_snapshot() else None
    log.info("分区合并完成", extra={"day": day.isoformat(), "rows": arrow.num_rows})
    return plan


def _same_day(partition: dict[str, Any], day: date) -> bool:
    for value in partition.values():
        if isinstance(value, datetime):
            return value.date() == day
        if isinstance(value, date):
            return value == day
    return False


def spark_compaction_sql(table: str = "lake.bronze.bronze_raw_event") -> list[str]:
    """生产推荐用 Spark 过程做合并：它按文件组重写，不锁分区。

    这里只生成语句，不在服务里执行——服务进程不该背 Spark 依赖。
    """

    return [
        f"CALL {table.split('.')[0]}.system.rewrite_data_files("
        f"table => '{table}', options => map('target-file-size-bytes', '536870912'))",
        f"CALL {table.split('.')[0]}.system.rewrite_manifests(table => '{table}')",
        f"CALL {table.split('.')[0]}.system.expire_snapshots("
        f"table => '{table}', older_than => TIMESTAMP '{{cutoff}}', retain_last => 5)",
    ]
