"""维度 SCD2（`lh_dim.dim_*`）：关闭旧版 + 插入新版，`[valid_from, valid_to)` 语义。

为什么必须做 SCD2 而不是"一张当前值表"
--------------------------------------
门架改桩号、收费站换所属路段、服务区改名都是**真实发生过**的。用当前值表回刷，
历史事实行会被新维度覆盖：去年 12 月的流量会按今年的路段归属重新分组，
报表口径每年都变，且无法复现。SCD2 的代价是行数翻几倍（维度本来就小），
换来的是"任何一条事实行都能按事件时间找到当时的维度版本"。

两条不变量（`test_silver_dims.py` 逐条断言）
-------------------------------------------
1. 同一 `dimension_id` 在任一时刻只有一条 `is_current=true`；
2. `[valid_from, valid_to)` 半开区间不重叠，`valid_to` 为空表示仍然有效。

写入方式：**整表覆盖**。维度表规模在千级（12 张表合计不超过十万行），
全量重写在一次 commit 内完成，天然幂等、天然原子；反过来用增量 delete+append
会因为两次 commit 之间的失败留下"旧版关了、新版没进"的空洞。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timezone
from typing import Any, Iterable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NamespaceAlreadyExistsError, NoSuchTableError
from pyiceberg.partitioning import PartitionField, PartitionSpec
from pyiceberg.schema import Schema
from pyiceberg.table import Table
from pyiceberg.transforms import BucketTransform

from .common import DIM_NAMESPACE, UNKNOWN, SilverError, to_decimal
from .tables import FieldSpec, build_schema, rows_to_arrow, table_arrow_schema

#: 派生维度的 source_system。正式主数据（`lh_source_registry` 之外的 MDM）接入后，
#: 这里改成真实源系统名；在此之前用固定值，保证 `dimension_id` 稳定可复现。
DIM_SOURCE_SYSTEM = "LAKEHOUSE"


@dataclass(frozen=True)
class DimSpec:
    name: str
    business_key: str
    attributes: tuple[tuple[str, str], ...]
    comment: str

    @property
    def identifier(self) -> str:
        return f"{DIM_NAMESPACE}.{self.name}"

    @property
    def fields(self) -> tuple[FieldSpec, ...]:
        head = (
            FieldSpec("dimension_id", "string", True, "source_system:business_key（03 §4.5）"),
            FieldSpec(self.business_key, "string", True, "业务键"),
        )
        attrs = tuple(
            FieldSpec(name, kind, False, f"{name}（SCD2 属性）")
            for name, kind in self.attributes
        )
        tail = (
            FieldSpec("source_system", "string", False, "维度来源系统"),
            FieldSpec("source_version", "string", False, "来源版本"),
            FieldSpec("valid_from", "timestamp", True, "生效时间（UTC），含"),
            FieldSpec("valid_to", "timestamp", False, "失效时间（UTC），不含；空表示仍有效"),
            FieldSpec("is_current", "bool", False, "是否当前版本"),
            FieldSpec("updated_at", "timestamp", False, "本行写入时间（UTC）"),
        )
        return head + attrs + tail

    @property
    def attribute_names(self) -> tuple[str, ...]:
        return tuple(name for name, _ in self.attributes)


DIM_SPECS: tuple[DimSpec, ...] = (
    DimSpec(
        "dim_gantry",
        "gantry_id",
        (
            ("gantry_code", "string"),
            ("gantry_name", "string"),
            ("road_code", "string"),
            ("section_code", "string"),
            ("org_code", "string"),
            ("longitude", "decimal10_6"),
            ("latitude", "decimal10_6"),
            ("pile_no", "string"),
            ("status", "string"),
        ),
        "门架维度（03 §4.5）",
    ),
    DimSpec(
        "dim_road",
        "road_code",
        (
            ("road_name", "string"),
            ("road_level", "string"),
            ("org_code", "string"),
            ("status", "string"),
        ),
        "路段维度",
    ),
    DimSpec(
        "dim_section",
        "section_code",
        (
            ("section_name", "string"),
            ("road_code", "string"),
            ("start_pile_no", "string"),
            ("end_pile_no", "string"),
            ("org_code", "string"),
            ("status", "string"),
        ),
        "区间维度",
    ),
    DimSpec(
        "dim_toll_station",
        "station_id",
        (
            ("station_code", "string"),
            ("station_name", "string"),
            ("road_code", "string"),
            ("section_code", "string"),
            ("org_code", "string"),
            ("longitude", "decimal10_6"),
            ("latitude", "decimal10_6"),
            ("status", "string"),
        ),
        "收费站维度",
    ),
    DimSpec(
        "dim_toll_lane",
        "lane_id",
        (
            ("lane_code", "string"),
            ("station_id", "string"),
            ("lane_type", "string"),
            ("direction", "string"),
            ("status", "string"),
        ),
        "收费车道维度",
    ),
    DimSpec(
        "dim_service_area",
        "service_area_id",
        (
            ("service_area_code", "string"),
            ("service_area_name", "string"),
            ("road_code", "string"),
            ("org_code", "string"),
            ("longitude", "decimal10_6"),
            ("latitude", "decimal10_6"),
            ("status", "string"),
        ),
        "服务区维度",
    ),
    DimSpec(
        "dim_boundary",
        "boundary_id",
        (
            ("boundary_code", "string"),
            ("boundary_name", "string"),
            ("adjacent_province", "string"),
            ("road_code", "string"),
            ("org_code", "string"),
            ("status", "string"),
        ),
        "省界维度",
    ),
    DimSpec(
        "dim_weigh_point",
        "weigh_point_id",
        (
            ("weigh_point_code", "string"),
            ("weigh_point_name", "string"),
            ("road_code", "string"),
            ("org_code", "string"),
            ("status", "string"),
        ),
        "称重点维度",
    ),
    DimSpec(
        "dim_camera",
        "camera_id",
        (
            ("camera_code", "string"),
            ("gantry_id", "string"),
            ("station_id", "string"),
            ("lane_id", "string"),
            ("status", "string"),
        ),
        "相机维度",
    ),
    DimSpec(
        "dim_device",
        "device_id",
        (
            ("device_code", "string"),
            ("device_type", "string"),
            ("road_code", "string"),
            ("section_code", "string"),
            ("org_code", "string"),
            ("status", "string"),
        ),
        "设备维度",
    ),
    DimSpec(
        "dim_organization",
        "org_code",
        (
            ("org_name", "string"),
            ("parent_org_code", "string"),
            ("status", "string"),
        ),
        "组织维度",
    ),
    DimSpec(
        "dim_vehicle_type",
        "vehicle_type_code",
        (
            ("vehicle_type_name", "string"),
            ("axle_count", "string"),
            ("status", "string"),
        ),
        "车型维度",
    ),
)

DIMS: dict[str, DimSpec] = {spec.name: spec for spec in DIM_SPECS}

#: 注册表 `facility.type` → 维度表。找不到映射时该来源不做维度关联（如 INCIDENT）。
FACILITY_DIM: dict[str, str] = {
    "GANTRY": "dim_gantry",
    "STATION": "dim_toll_station",
    "BOUNDARY": "dim_boundary",
    "SERVICE_AREA": "dim_service_area",
    "WEIGH": "dim_weigh_point",
    "ROAD": "dim_road",
    "SECTION": "dim_section",
    "DEVICE": "dim_device",
}


@dataclass(frozen=True)
class DimCandidate:
    """从事实行里观察到的维度候选。用于 SCD2 播种（本轮没有 MDM 主数据接入）。"""

    dim: str
    business_key: str
    attributes: Mapping[str, Any] = field(default_factory=dict)
    source_system: str = DIM_SOURCE_SYSTEM

    @property
    def dimension_id(self) -> str:
        return f"{self.source_system}:{self.business_key}"


@dataclass(frozen=True)
class DimMatch:
    dimension_id: str | None
    version: datetime | None
    is_current: bool = False
    row: Mapping[str, Any] | None = None

    @property
    def matched(self) -> bool:
        return self.dimension_id is not None


UNKNOWN_MATCH = DimMatch(dimension_id=None, version=None, is_current=False, row=None)


@dataclass
class DimApplyResult:
    dim: str
    inserted: int = 0
    closed: int = 0
    unchanged: int = 0
    conflicts: int = 0
    total_rows: int = 0


def _signature(values: Mapping[str, Any], names: Iterable[str]) -> tuple[Any, ...]:
    """属性快照，既用于判等也用于「取更完整的一条」的大小比较。

    列里出现 None 时直接放原值会让 tuple 比较炸掉（`None > "str"` 是 TypeError）。
    这里把每列包成 `(是否为空, 值)`：一边为空时只比第一个元素就短路，
    两边都不为空时类型一致，仍按原值比大小。空值排在最后（视为最不完整）。
    """

    out = []
    for name in names:
        value = values.get(name)
        if isinstance(value, float):
            value = round(value, 6)
        out.append((value is None, "" if value is None else value))
    return tuple(out)


def _coerce_attr(kind: str, value: Any) -> Any:
    if value is None:
        return None
    if kind == "decimal10_6":
        return to_decimal(value, scale=6)
    text = str(value).strip()
    return text or None


def _dim_partition(schema: Schema, business_key: str) -> PartitionSpec:
    """`bucket(16, key)`（03 §4.5）。桶数固定，改桶数要重写数据，别随手改。"""

    source_id = schema.find_field(business_key).field_id
    return PartitionSpec(
        PartitionField(
            source_id=source_id,
            field_id=1000,
            transform=BucketTransform(16),
            name=f"{business_key}_bucket",
        )
    )


def ensure_dim_tables(catalog: Catalog, *, only: Iterable[str] | None = None) -> dict[str, Table]:
    wanted = set(only) if only is not None else set(DIMS)
    unknown = wanted - set(DIMS)
    if unknown:
        raise SilverError("SCHEMA", f"未知的维度表：{sorted(unknown)}")
    try:
        catalog.create_namespace_if_not_exists(DIM_NAMESPACE)
    except NamespaceAlreadyExistsError:
        pass

    tables: dict[str, Table] = {}
    for name in sorted(wanted):
        spec = DIMS[name]
        try:
            table = catalog.load_table(spec.identifier)
        except NoSuchTableError:
            schema = build_schema(spec.fields)
            table = catalog.create_table(
                identifier=spec.identifier,
                schema=schema,
                partition_spec=_dim_partition(schema, spec.business_key),
                properties={
                    "format-version": "2",
                    "write.parquet.compression-codec": "zstd",
                    "write.distribution-mode": "hash",
                    "write.metadata.delete-after-commit.enabled": "true",
                    "comment": spec.comment,
                },
            )
        tables[name] = table
    return tables


class DimensionStore:
    """维度读写门面：建表、SCD2 变更、按事件时间解析版本。

    解析失败（维度未命中）**不抛异常**：02 §6.2 要求写 `UNKNOWN` + `DIM_MISS`，
    让 Gold 把"维度缺失"单独列出来，而不是让整批作业失败。
    """

    def __init__(
        self,
        catalog: Catalog,
        *,
        clock: Any = None,
    ) -> None:
        self.catalog = catalog
        self._clock = clock or (lambda: datetime.now(timezone.utc).replace(tzinfo=None))
        self._tables: dict[str, Table] = {}

    # -- 建表 ---------------------------------------------------------
    def ensure(self, only: Iterable[str] | None = None) -> dict[str, Table]:
        self._tables.update(ensure_dim_tables(self.catalog, only=only))
        return dict(self._tables)

    def table(self, dim: str) -> Table:
        if dim not in self._tables:
            self._tables[dim] = ensure_dim_tables(self.catalog, only=[dim])[dim]
        return self._tables[dim]

    # -- 读取 ---------------------------------------------------------
    def rows(self, dim: str) -> list[dict[str, Any]]:
        return self.table(dim).scan().to_arrow().to_pylist()

    def snapshot(self, dims: Iterable[str] | None = None) -> dict[str, list[dict[str, Any]]]:
        wanted = list(dims) if dims is not None else list(DIMS)
        return {dim: self.rows(dim) for dim in wanted}

    @staticmethod
    def resolve(
        snapshot: Mapping[str, Sequence[Mapping[str, Any]]],
        dim: str,
        business_key: str | None,
        event_time: datetime | None,
    ) -> DimMatch:
        """按事件时间落在 `[valid_from, valid_to)` 的版本（03 §4.5）。"""

        if not business_key or business_key == UNKNOWN:
            return UNKNOWN_MATCH
        candidates = [
            row for row in snapshot.get(dim, ()) if _row_key(row, dim) == business_key
        ]
        if not candidates:
            return UNKNOWN_MATCH

        moment = event_time
        if moment is None:
            current = [r for r in candidates if r.get("is_current")]
            chosen = current[0] if current else max(candidates, key=lambda r: r.get("valid_from") or datetime.min)
            return DimMatch(
                dimension_id=chosen.get("dimension_id"),
                version=chosen.get("valid_from"),
                is_current=bool(chosen.get("is_current")),
                row=chosen,
            )

        for row in candidates:
            valid_from = row.get("valid_from")
            valid_to = row.get("valid_to")
            if valid_from is None:
                continue
            if valid_from <= moment and (valid_to is None or moment < valid_to):
                return DimMatch(
                    dimension_id=row.get("dimension_id"),
                    version=valid_from,
                    is_current=bool(row.get("is_current")),
                    row=row,
                )
        # 事件时间早于所有版本（历史补录）：退回最早版本并明确标记非当前
        earliest = min(candidates, key=lambda r: r.get("valid_from") or datetime.max)
        return DimMatch(
            dimension_id=earliest.get("dimension_id"),
            version=earliest.get("valid_from"),
            is_current=False,
            row=earliest,
        )

    # -- 写入 ---------------------------------------------------------
    def apply(
        self,
        dim: str,
        records: Iterable[DimCandidate | Mapping[str, Any]],
        *,
        now: datetime | None = None,
    ) -> DimApplyResult:
        """应用一批维度变更（SCD2）。

        同一 `dimension_id` 在同一批里出现多次时，按"属性签名"确定性选一条
        （签名大的胜出），而不是按输入顺序 —— 输入顺序取决于 Kafka 到达顺序，
        重跑一次就可能换一个赢家，维度版本会抖动。
        """

        spec = DIMS[dim]
        moment = now or self._clock()
        table = self.table(dim)
        existing = table.scan().to_arrow().to_pylist()

        by_key: dict[str, list[dict[str, Any]]] = {}
        for row in existing:
            by_key.setdefault(str(row.get(spec.business_key)), []).append(row)

        # 同一批内去重：同 key 取属性签名最大者
        pending: dict[str, DimCandidate] = {}
        conflicts = 0
        for record in records:
            candidate = record if isinstance(record, DimCandidate) else _candidate_from_mapping(spec, record)
            if not candidate.business_key or candidate.business_key == UNKNOWN:
                continue
            previous = pending.get(candidate.business_key)
            if previous is None:
                pending[candidate.business_key] = candidate
                continue
            if _signature(previous.attributes, spec.attribute_names) != _signature(
                candidate.attributes, spec.attribute_names
            ):
                conflicts += 1
                if _signature(candidate.attributes, spec.attribute_names) > _signature(
                    previous.attributes, spec.attribute_names
                ):
                    pending[candidate.business_key] = candidate

        result = DimApplyResult(dim=dim, conflicts=conflicts)
        for key in sorted(pending):
            candidate = pending[key]
            versions = by_key.setdefault(key, [])
            current = next((row for row in versions if row.get("is_current")), None)
            attributes = {
                name: _coerce_attr(kind, candidate.attributes.get(name))
                for name, kind in spec.attributes
            }
            if current is not None and _signature(current, spec.attribute_names) == _signature(
                attributes, spec.attribute_names
            ):
                result.unchanged += 1
                continue
            if current is not None:
                current["valid_to"] = moment
                current["is_current"] = False
                result.closed += 1
            versions.append(
                {
                    "dimension_id": candidate.dimension_id,
                    spec.business_key: key,
                    **attributes,
                    "source_system": candidate.source_system,
                    "source_version": None,
                    "valid_from": moment,
                    "valid_to": None,
                    "is_current": True,
                    "updated_at": moment,
                }
            )
            result.inserted += 1

        all_rows = [row for key in sorted(by_key) for row in by_key[key]]
        result.total_rows = len(all_rows)
        self._rewrite(table, spec, all_rows, had_rows=bool(existing))
        return result

    def _rewrite(
        self,
        table: Table,
        spec: DimSpec,
        rows: list[dict[str, Any]],
        *,
        had_rows: bool,
    ) -> None:
        from pyiceberg.expressions import AlwaysTrue

        if not rows:
            if had_rows:
                table.delete(AlwaysTrue())
            return
        arrow = rows_to_arrow(
            _DimTableSpecAdapter(spec), rows, arrow_schema=table_arrow_schema(table)
        )
        if not had_rows:
            # 空表直接 append：省掉一次"删除 0 个文件"的空快照（会刷警告日志）
            table.append(arrow)
            return
        table.overwrite(arrow)

    # -- 从事实表播种 -------------------------------------------------
    def refresh_from_facts(
        self,
        fact_tables: Mapping[str, Table],
        *,
        business_date: date | None = None,
        now: datetime | None = None,
    ) -> dict[str, DimApplyResult]:
        """用事实行里观察到的键与属性播种维度。

        本轮没有 MDM 主数据接口（写域在 T-10/T-11 之外），但 Gold 的 join 需要维度
        版本号，否则每条事实都是 `DIM_MISS`。折中办法：把事实里出现的设施键
        作为维度候选——**只补不猜**，属性缺失就留空，等主数据接入后由 SCD2 自然
        产生新版本。
        """

        moment = now or self._clock()
        collected: dict[str, dict[str, DimCandidate]] = {name: {} for name in DIMS}
        for source in FACT_DIM_SOURCES:
            table = fact_tables.get(source.fact_table)
            if table is None:
                continue
            for row in _scan_rows(table, business_date):
                for key_column in source.key_columns:
                    key = row.get(key_column)
                    if not key or key == UNKNOWN:
                        continue
                    attributes = {
                        attr: row.get(column) for attr, column in source.attributes.items()
                    }
                    candidate = DimCandidate(
                        dim=source.dim,
                        business_key=str(key),
                        attributes=attributes,
                    )
                    previous = collected[source.dim].get(candidate.business_key)
                    if previous is None or _signature(
                        candidate.attributes, DIMS[source.dim].attribute_names
                    ) > _signature(previous.attributes, DIMS[source.dim].attribute_names):
                        collected[source.dim][candidate.business_key] = candidate

        results: dict[str, DimApplyResult] = {}
        for dim, candidates in collected.items():
            if not candidates:
                continue
            results[dim] = self.apply(dim, candidates.values(), now=moment)
        return results


def _row_key(row: Mapping[str, Any], dim: str) -> Any:
    return row.get(DIMS[dim].business_key)


def _candidate_from_mapping(spec: DimSpec, record: Mapping[str, Any]) -> DimCandidate:
    key = record.get(spec.business_key)
    attributes = {name: record.get(name) for name in spec.attribute_names}
    return DimCandidate(
        dim=spec.name,
        business_key=str(key) if key is not None else "",
        attributes=attributes,
        source_system=str(record.get("source_system") or DIM_SOURCE_SYSTEM),
    )


def _scan_rows(table: Table, business_date: date | None) -> list[dict[str, Any]]:
    if business_date is None:
        return table.scan().to_arrow().to_pylist()
    from pyiceberg.expressions import EqualTo

    return table.scan(row_filter=EqualTo("business_date", business_date)).to_arrow().to_pylist()


@dataclass(frozen=True)
class FactDimSource:
    """事实表 → 维度 的播种规则（显式列出，不做名字推断）。"""

    fact_table: str
    dim: str
    key_columns: tuple[str, ...]
    attributes: Mapping[str, str]


FACT_DIM_SOURCES: tuple[FactDimSource, ...] = (
    FactDimSource(
        "dwd_gantry_capture",
        "dim_gantry",
        ("gantry_id",),
        {
            "gantry_code": "facility_code",
            "road_code": "road_code",
            "section_code": "section_code",
            "org_code": "org_code",
            "longitude": "longitude",
            "latitude": "latitude",
            "pile_no": "pile_no",
        },
    ),
    FactDimSource(
        "dwd_station_capture",
        "dim_toll_station",
        ("station_id",),
        {
            "station_code": "facility_code",
            "road_code": "road_code",
            "section_code": "section_code",
            "org_code": "org_code",
            "longitude": "longitude",
            "latitude": "latitude",
        },
    ),
    FactDimSource(
        "dwd_boundary_capture",
        "dim_boundary",
        ("boundary_id",),
        {
            "boundary_code": "facility_code",
            "adjacent_province": "adjacent_province",
            "road_code": "road_code",
            "org_code": "org_code",
        },
    ),
    FactDimSource(
        "dwd_service_area_capture",
        "dim_service_area",
        ("service_area_id",),
        {
            "service_area_code": "facility_code",
            "road_code": "road_code",
            "org_code": "org_code",
            "longitude": "longitude",
            "latitude": "latitude",
        },
    ),
    FactDimSource(
        "dwd_weigh_event",
        "dim_weigh_point",
        ("weigh_point_id",),
        {
            "weigh_point_code": "facility_code",
            "road_code": "road_code",
            "org_code": "org_code",
        },
    ),
    FactDimSource(
        "dwd_toll_transaction",
        "dim_toll_station",
        ("entry_station_id", "exit_station_id"),
        {
            "station_code": "facility_code",
            "org_code": "org_code",
        },
    ),
    FactDimSource(
        "dwd_toll_entry",
        "dim_toll_station",
        ("station_id",),
        {"station_code": "facility_code", "org_code": "org_code"},
    ),
    FactDimSource(
        "dwd_toll_exit",
        "dim_toll_station",
        ("station_id",),
        {"station_code": "facility_code", "org_code": "org_code"},
    ),
    FactDimSource(
        "dwd_vehicle_location",
        "dim_device",
        ("device_id",),
        {"device_code": "device_id", "road_code": "road_code", "org_code": "org_code"},
    ),
    FactDimSource(
        "dwd_device_status",
        "dim_device",
        ("device_id",),
        {
            "device_code": "device_id",
            "device_type": "device_type",
            "road_code": "road_code",
            "section_code": "section_code",
        },
    ),
    FactDimSource(
        "dwd_incident",
        "dim_section",
        ("section_code",),
        {"road_code": "road_code"},
    ),
)

# 组织与车型维度从任意事实行都能拿到，单独列出避免在 FACT_DIM_SOURCES 里重复
ORG_ATTRIBUTES = ("org_code",)
VEHICLE_TYPE_COLUMN = "vehicle_type_code"


class _DimTableSpecAdapter:
    """把 `DimSpec` 适配成 `tables.rows_to_arrow` 需要的形状（只用到 fields/identifier）。"""

    def __init__(self, spec: DimSpec) -> None:
        self.spec = spec
        self.fields = spec.fields
        self.identifier = spec.identifier

    @property
    def name(self) -> str:
        return self.spec.name

    @property
    def column_names(self) -> tuple[str, ...]:
        return tuple(f.name for f in self.fields)


__all__ = [
    "DIMS",
    "DIM_SOURCE_SYSTEM",
    "DIM_SPECS",
    "DimApplyResult",
    "DimCandidate",
    "DimMatch",
    "DimSpec",
    "DimensionStore",
    "FACILITY_DIM",
    "FACT_DIM_SOURCES",
    "UNKNOWN_MATCH",
    "ensure_dim_tables",
]
