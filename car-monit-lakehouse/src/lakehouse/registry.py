"""来源注册表（附录 D）的运行时视图。

注册表是契约的唯一来源：主题、主键、时区、车牌列、支持的操作、保留期都从
`docs/unified-platform/appendix/D-来源注册表.json` 读，代码里不复制一份常量。
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from typing import Any, Iterator


class RegistryError(RuntimeError):
    pass


def repo_root() -> Path:
    """从本文件向上找到仓库根（含 docs/ 与 contracts/ 的那一层）。"""
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "docs" / "unified-platform").is_dir() and (
            parent / "contracts" / "unified-platform"
        ).is_dir():
            return parent
    # 退化为"服务目录的上一级"，便于单测注入
    return here.parents[3]


def default_registry_path() -> Path:
    return repo_root() / "docs" / "unified-platform" / "appendix" / "D-来源注册表.json"


def default_contracts_dir() -> Path:
    return repo_root() / "contracts" / "unified-platform" / "json-schema"


@dataclass(frozen=True)
class SourceDef:
    source_system: str
    source_event_type: str
    event_type: str
    schema_ref: str
    topic: str
    ods_table: str | None
    pk_columns: tuple[str, ...]
    pk_fallback: tuple[str, ...]
    point_uuid_columns: tuple[str, ...]
    business_time_column: str
    timezone: str
    plate_column: str | None
    plate_color_column: str | None
    facility_type: str
    direction_fields: tuple[str, ...]
    retention_days: int
    supported_operations: tuple[str, ...]
    max_latency_minutes: int
    owner: str
    dlq_topic: str | None

    @property
    def key(self) -> str:
        return f"{self.source_system}.{self.source_event_type}"

    def supports(self, operation: str) -> bool:
        return operation in self.supported_operations


@dataclass(frozen=True)
class Registry:
    version: str
    date: str
    tenant: str
    sources: tuple[SourceDef, ...]

    def __post_init__(self) -> None:
        index = {s.key: s for s in self.sources}
        if len(index) != len(self.sources):
            raise RegistryError("注册表里存在重复的 (sourceSystem, sourceEventType)")

    @lru_cache(maxsize=None)  # type: ignore[misc]
    def _index(self) -> dict[str, SourceDef]:
        return {s.key: s for s in self.sources}

    def get(self, source_system: str, source_event_type: str) -> SourceDef | None:
        return self._index().get(f"{source_system}.{source_event_type}")

    def require(self, source_system: str, source_event_type: str) -> SourceDef:
        found = self.get(source_system, source_event_type)
        if found is None:
            raise RegistryError(f"未注册的来源 {source_system}.{source_event_type}")
        return found

    def topics(self) -> list[str]:
        return sorted({s.topic for s in self.sources})

    def __iter__(self) -> Iterator[SourceDef]:
        return iter(self.sources)

    def __len__(self) -> int:
        return len(self.sources)


def _tuple(value: Any) -> tuple[str, ...]:
    if not value:
        return ()
    if isinstance(value, str):
        return (value,)
    return tuple(str(v) for v in value)


def load_registry(path: str | Path | None = None) -> Registry:
    p = Path(path) if path else default_registry_path()
    if not p.exists():
        raise RegistryError(f"来源注册表不存在：{p}")
    data = json.loads(p.read_text(encoding="utf-8"))
    sources: list[SourceDef] = []
    for raw in data.get("sources", []):
        pk = raw.get("primaryKey", {}) or {}
        bt = raw.get("businessTime", {}) or {}
        plate = raw.get("plate", {}) or {}
        ops = raw.get("operations", {}) or {}
        sla = raw.get("sla", {}) or {}
        dlq = raw.get("dlq", {}) or {}
        sources.append(
            SourceDef(
                source_system=raw["sourceSystem"],
                source_event_type=raw["sourceEventType"],
                event_type=raw["eventType"],
                schema_ref=raw.get("schemaRef", ""),
                topic=(raw.get("transport", {}) or {}).get("topic", ""),
                ods_table=raw.get("odsTable"),
                pk_columns=_tuple(pk.get("columns")),
                pk_fallback=_tuple(pk.get("fallback")),
                point_uuid_columns=_tuple(pk.get("pointUuid")),
                business_time_column=bt.get("column", ""),
                timezone=bt.get("timezone", "Asia/Shanghai"),
                plate_column=plate.get("column"),
                plate_color_column=plate.get("colorColumn"),
                facility_type=(raw.get("facility", {}) or {}).get("type", ""),
                direction_fields=_tuple((raw.get("direction", {}) or {}).get("fields")),
                retention_days=int(raw.get("retentionDays", 0)),
                supported_operations=_tuple(ops.get("supported")),
                max_latency_minutes=int(sla.get("maxLatencyMinutes", 0)),
                owner=raw.get("owner", ""),
                dlq_topic=dlq.get("topic"),
            )
        )
    return Registry(
        version=str(data.get("version", "")),
        date=str(data.get("date", "")),
        tenant=str(data.get("tenant", "")),
        sources=tuple(sources),
    )
