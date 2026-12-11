"""设备日可用性：`dwd_device_status` 状态流水 → 每设备每日在线分钟。

为什么必须派生，不能让 Gold 自己算
--------------------------------
Gold 的 `equipment.online_rate` = `SUM(online_minutes) / SUM(expected_minutes)`，
`equipment.collection_completeness` = `actual_samples / expected_samples`。
这两组数都要求"一天里设备应该在线多久 / 应该上报多少次"，而状态流水里只有
"什么时候变成了什么状态"。把区间积分塞进 Gold 的聚合里，等于让每个指标各自
实现一遍心跳超时规则——三处实现迟早有两种结果。

所以积分在这里做一次，Gold 只读结果（`dwd_device_availability`，列名与指标的
分子/分母逐字对应）。

三条口径（都写在代码里，不留给读者猜）
------------------------------------
1. **缺报 > 10 分钟计离线**（09 §5 / M-024）：设备 `ONLINE` 后，只记到
   `min(下一次上报, 本次上报 + 10min)`。不是"记到下一次上报"——那样一台中午
   断电、晚上才重启的设备会凭空多出 8 小时在线。
2. **状态未知不计在线**：`UNKNOWN` 与"当日没有任何上报"都不给在线分钟。
   宁可低估，也不要让"没数据"变成"在线"。
3. **应在线分钟默认整日 1440**：本轮没有排班/计划维护源（09 §5 要求扣除），
   所以 `schedule_source=DEFAULT_1440` 显式写进每一行，让下游能一眼看出
   "这个分母是默认值，不是排班算出来的"。接排班源后改这一列，不改表结构。

当日未闭合怎么办
----------------
`expected_minutes` 恒为 1440，因此**只对已闭合的业务日物化**（批式作业跑 T-1）。
若对当天运行，在线率会被系统性低估；这个方向比高估安全，但仍应在调度上避免。
刻意不做"按当前时刻截断"：那会让同一天重跑两次得到不同的行，破坏幂等。
"""

from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from typing import Any, Callable, Iterable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.expressions import EqualTo
from pyiceberg.table import Table

from ..logging import get_logger
from . import common as C
from .tables import TABLES, ensure_silver_tables, rows_to_arrow, table_arrow_schema

log = get_logger("lakehouse.silver.availability")

#: 心跳间隔。`expected_samples = expected_minutes // 该值`。
#: 1 分钟的依据：09 §5 "缺报 > 10 分钟计离线" 隐含 1 分钟级心跳；若现场是 5 分钟
#: 一次，把这里改成 5 即可，表结构不用动（`schedule_source` 里会带出实际值）。
SAMPLE_INTERVAL_MINUTES = 1
#: 超过这个间隔没有上报，在线时长停止累计（09 §5）。
HEARTBEAT_TIMEOUT_MINUTES = 10
#: 一个完整业务日的分钟数（无排班源时的应在线分钟）。
EXPECTED_MINUTES_PER_DAY = 24 * 60

#: 应在线分钟的来源标记，写进 `schedule_source` 列。
SCHEDULE_DEFAULT = "DEFAULT_1440"

STATUS_SOURCE = "DEVICE_PLATFORM.DeviceStatus"
ONLINE = "ONLINE"

AVAILABILITY_TABLE = "dwd_device_availability"
STATUS_TABLE = "dwd_device_status"

BUSINESS_TZ = "Asia/Shanghai"


@dataclass
class AvailabilityResult:
    business_date: date
    devices: int = 0
    written: int = 0
    unchanged: bool = False
    status_rows: int = 0
    ignored_rows: int = 0
    elapsed_s: float = 0.0
    rows: list[dict[str, Any]] = field(default_factory=list)

    def as_dict(self) -> dict[str, Any]:
        return {
            "businessDate": self.business_date.isoformat(),
            "devices": self.devices,
            "written": self.written,
            "unchanged": self.unchanged,
            "statusRows": self.status_rows,
            "ignoredRows": self.ignored_rows,
            "elapsedSeconds": round(self.elapsed_s, 3),
        }


# ---------------------------------------------------------------------------
# 区间积分
# ---------------------------------------------------------------------------


def day_bounds(business_date: date, tz: str = BUSINESS_TZ) -> tuple[datetime, datetime]:
    """业务日的 UTC 半开区间 `[start, end)`；naive UTC（与 Silver 全表一致）。"""

    start_local = datetime.combine(business_date, datetime.min.time())
    end_local = start_local + timedelta(days=1)
    start = C.to_naive_utc(_attach(start_local, tz))
    end = C.to_naive_utc(_attach(end_local, tz))
    return start, end


def _attach(value: datetime, tz: str) -> datetime:
    from zoneinfo import ZoneInfo

    try:
        zone = ZoneInfo(tz)
    except Exception:  # noqa: BLE001 - 与 common.business_date_of 同一降级策略
        from datetime import timezone

        zone = timezone(timedelta(hours=8))
    return value.replace(tzinfo=zone)


def _is_live(row: Mapping[str, Any]) -> bool:
    if row.get("is_deleted"):
        return False
    return row.get("is_current") is not False


def _events(rows: Iterable[Mapping[str, Any]]) -> list[tuple[datetime, str]]:
    """取出 `(时间, 状态)` 并按时间排序；同一时刻的多条按状态名定序（确定性）。

    同一时刻两条相反状态（源系统补发）不是"取最后一条"能解决的：那取决于输入
    顺序，重跑就会变。这里用状态名的字典序定序，保证同一批输入永远同一结果。
    """

    out: list[tuple[datetime, str]] = []
    for row in rows:
        if not _is_live(row):
            continue
        when = row.get("event_time")
        if not isinstance(when, datetime):
            continue
        status = str(row.get("online_status") or C.UNKNOWN).strip().upper() or C.UNKNOWN
        out.append((C.to_naive_utc(when), status))
    out.sort(key=lambda item: (item[0], item[1]))
    return out


def online_seconds(
    events: Sequence[tuple[datetime, str]],
    window_start: datetime,
    window_end: datetime,
    *,
    timeout: timedelta = timedelta(minutes=HEARTBEAT_TIMEOUT_MINUTES),
) -> int:
    """在线秒数：只在 `[window_start, window_end)` 内累计，超时即止。"""

    if not events or window_end <= window_start:
        return 0

    # 窗口前的最后一条决定"进入窗口时的状态"，否则 0 点前就在线的设备会被算成
    # 0 点后才上线，白白丢掉从 0 点到首次上报这段时间。
    carry: tuple[datetime, str] | None = None
    inside: list[tuple[datetime, str]] = []
    for when, status in events:
        if when < window_start:
            carry = (when, status)
        else:
            inside.append((when, status))

    total = 0.0
    if carry is not None and carry[1] == ONLINE:
        start = window_start
        stop = min(carry[0] + timeout, window_end)
        if inside:
            stop = min(stop, inside[0][0])
        total += max((stop - start).total_seconds(), 0.0)

    for index, (when, status) in enumerate(inside):
        if status != ONLINE:
            continue
        start = max(when, window_start)
        if start >= window_end:
            break
        stop = min(when + timeout, window_end)
        if index + 1 < len(inside):
            stop = min(stop, inside[index + 1][0])
        total += max((stop - start).total_seconds(), 0.0)

    return int(total)


def _last_value(rows: Sequence[Mapping[str, Any]], column: str) -> Any:
    """按**事件时间**取最后一个非空值（不能按输入顺序：批量重放会打乱）。"""

    ordered = sorted(
        rows,
        key=lambda row: (
            row.get("event_time") if isinstance(row.get("event_time"), datetime) else datetime.min,
            str(row.get("online_status") or ""),
        ),
    )
    for row in reversed(ordered):
        value = row.get(column)
        if value not in (None, ""):
            return value
    return None


# ---------------------------------------------------------------------------
# 行构造
# ---------------------------------------------------------------------------


def compute_availability(
    rows: Iterable[Mapping[str, Any]],
    *,
    business_date: date,
    tz: str = BUSINESS_TZ,
    sample_interval_minutes: int = SAMPLE_INTERVAL_MINUTES,
    timeout_minutes: int = HEARTBEAT_TIMEOUT_MINUTES,
    expected_minutes: int = EXPECTED_MINUTES_PER_DAY,
) -> list[dict[str, Any]]:
    """一批状态流水 → 每设备一行的日可用性（列名同 `dwd_device_availability`）。

    没有上报的设备**不产出行**：既不知道它存在，也不知道它应该在线多久，
    补一行 0/1440 会把"没接入"算成"全掉线"。
    """

    start, end = day_bounds(business_date, tz)
    by_device: dict[str, list[Mapping[str, Any]]] = {}
    for row in rows:
        if not _is_live(row):
            continue
        device = str(row.get("device_id") or "").strip()
        if not device:
            continue
        by_device.setdefault(device, []).append(row)

    timeout = timedelta(minutes=timeout_minutes)
    out: list[dict[str, Any]] = []
    for device in sorted(by_device):
        device_rows = by_device[device]
        events = _events(device_rows)
        if not events:
            continue
        inside = [(when, status) for when, status in events if start <= when < end]
        seconds = online_seconds(events, start, end, timeout=timeout)
        samples = len(inside)
        last_seen = inside[-1][0] if inside else None
        first_seen = inside[0][0] if inside else None

        # 当日没有上报（只有窗口前的状态）时不产出行：这天它有没有活着，
        # 从数据上无法判断，写 0 在线等于凭空判它掉线一整天。
        if samples == 0:
            continue

        org_code = _last_value(device_rows, "org_code")
        device_type = _last_value(device_rows, "device_type")
        flags: list[str] = []
        if not org_code:
            flags.append(C.DIM_MISS)

        row: dict[str, Any] = {name: None for name in TABLES[AVAILABILITY_TABLE].column_names}
        row.update(
            {
                "event_id": f"LAKEHOUSE:DeviceAvailability:{device}:{business_date.isoformat()}",
                "event_type": "DEVICE_AVAILABILITY",
                "source_system": "LAKEHOUSE",
                "source_event_type": "DeviceAvailability",
                "source_key": f"{device}:{business_date.isoformat()}",
                # 版本号取业务日：同一天重跑版本不变 → 收敛到同一行
                "source_version": business_date.isoformat(),
                "operation": "SNAPSHOT",
                "event_time": start,
                "business_date": business_date,
                "ingest_time": last_seen or start,
                "facility_id": device,
                "facility_code": device,
                "org_code": org_code,
                "quality_flags": sorted(flags),
                "is_current": True,
                "is_deleted": False,
                "algorithm_version": C.ALGORITHM_VERSION,
                "load_date": business_date,
                "raw_ref": f"silver:{STATUS_TABLE}:{business_date.isoformat()}",
                "device_id": device,
                "device_type": device_type,
                "online_minutes": seconds // 60,
                "expected_minutes": expected_minutes,
                "actual_samples": samples,
                "expected_samples": expected_minutes // max(sample_interval_minutes, 1),
                "first_seen_time": first_seen,
                "last_seen_time": last_seen,
                "schedule_source": SCHEDULE_DEFAULT
                if expected_minutes == EXPECTED_MINUTES_PER_DAY
                else f"EXPLICIT_{expected_minutes}",
                "status_source": STATUS_SOURCE,
            }
        )
        out.append(row)
    return out


# ---------------------------------------------------------------------------
# 落表
# ---------------------------------------------------------------------------


def _fingerprint(rows: Iterable[Mapping[str, Any]]) -> list[str]:
    return sorted(
        json.dumps(dict(row), ensure_ascii=False, sort_keys=True, default=str) for row in rows
    )


def write_availability(
    table: Table,
    rows: Sequence[Mapping[str, Any]],
    business_date: date,
) -> tuple[int, bool]:
    """整日分区覆盖写；内容未变则不写（不新增快照）。返回 `(写入行数, 是否未变)`。"""

    existing = table.scan(row_filter=EqualTo("business_date", business_date)).to_arrow().to_pylist()
    if _fingerprint(rows) == _fingerprint(existing):
        return len(existing), True
    arrow = rows_to_arrow(
        TABLES[AVAILABILITY_TABLE], rows, arrow_schema=table_arrow_schema(table)
    )
    table.overwrite(
        arrow,
        overwrite_filter=EqualTo("business_date", business_date),
        snapshot_properties={
            "lakehouse.silver.rows": str(len(rows)),
            "lakehouse.silver.algorithm": C.ALGORITHM_VERSION,
            "lakehouse.silver.business_date": business_date.isoformat(),
            "lakehouse.silver.job": "device_availability",
        },
    )
    return len(rows), False


def materialize(
    catalog: Catalog,
    *,
    business_date: date,
    rows: Iterable[Mapping[str, Any]] | None = None,
    status_table: Table | None = None,
    clock: Callable[[], float] = time.time,
    **kwargs: Any,
) -> AvailabilityResult:
    """读当日状态流水 → 算 → 覆盖写当日分区。

    `rows` 给单测/回放用；生产走 `status_table`。两者都没给时报错，不静默返回空。
    """

    started = clock()
    tables = ensure_silver_tables(catalog, only=[AVAILABILITY_TABLE])
    target = tables[AVAILABILITY_TABLE]

    if rows is None:
        if status_table is None:
            from pyiceberg.exceptions import NoSuchTableError

            try:
                status_table = catalog.load_table(f"{C.SILVER_NAMESPACE}.{STATUS_TABLE}")
            except NoSuchTableError as exc:
                raise C.SilverError(
                    "PIPELINE",
                    f"{STATUS_TABLE} 不存在，无法派生设备可用性",
                ) from exc
        source_rows = status_table.scan(
            row_filter=EqualTo("business_date", business_date)
        ).to_arrow().to_pylist()
    else:
        source_rows = [dict(row) for row in rows]

    computed = compute_availability(source_rows, business_date=business_date, **kwargs)
    written, unchanged = write_availability(target, computed, business_date)
    result = AvailabilityResult(
        business_date=business_date,
        devices=len(computed),
        written=written,
        unchanged=unchanged,
        status_rows=len(source_rows),
        elapsed_s=clock() - started,
        rows=computed,
    )
    log.info("设备日可用性物化完成", extra=result.as_dict())
    return result


__all__ = [
    "AVAILABILITY_TABLE",
    "AvailabilityResult",
    "EXPECTED_MINUTES_PER_DAY",
    "HEARTBEAT_TIMEOUT_MINUTES",
    "SAMPLE_INTERVAL_MINUTES",
    "STATUS_TABLE",
    "compute_availability",
    "day_bounds",
    "materialize",
    "online_seconds",
    "write_availability",
]
