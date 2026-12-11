"""数据质量规则。

分两级，语义不同，不能混：

- `error`：**拒收**，进死信。收了会污染下游，且无法在 Silver 修（比如来源没注册、
  payloadHash 对不上、时间在 2100 年）。
- `warn`：**收下并计数**。Bronze 保真，问题留痕，Silver 再打标（比如坐标越界、
  车牌为空、轨迹点缺 pointUuid）。

规则编号与 02 §13 的 DQ 表对齐，便于把指标反查到文档。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any, Mapping

from . import jcs
from .config import LimitsConfig
from .envelope import Envelope
from .message import Message
from .registry import SourceDef

SEVERITY_ERROR = "error"
SEVERITY_WARN = "warn"

_COORD_KEYS = {
    "lon": ("longitude", "lon", "lng", "gcjLon", "wgsLon"),
    "lat": ("latitude", "lat", "gcjLat", "wgsLat"),
}


@dataclass(frozen=True)
class Violation:
    rule: str
    severity: str
    message: str
    detail: Mapping[str, Any] = field(default_factory=dict)

    @property
    def blocking(self) -> bool:
        return self.severity == SEVERITY_ERROR


class DataQuality:
    def __init__(self, limits: LimitsConfig) -> None:
        self.limits = limits

    def check(
        self,
        env: Envelope,
        msg: Message,
        source: SourceDef,
        *,
        now: datetime,
    ) -> list[Violation]:
        out: list[Violation] = []

        if not env.event_id:
            out.append(Violation("DQ-001", SEVERITY_ERROR, "eventId 为空"))
        if not env.source_key:
            out.append(Violation("DQ-001", SEVERITY_ERROR, "sourceKey 为空"))
        if not env.event_time:
            out.append(Violation("DQ-001", SEVERITY_ERROR, "eventTime 为空"))

        if source.supported_operations and env.operation not in source.supported_operations:
            out.append(
                Violation(
                    "DQ-002",
                    SEVERITY_ERROR,
                    f"{source.key} 不支持 operation={env.operation}",
                    {"supported": list(source.supported_operations)},
                )
            )

        if env.payload_hash:
            expected = jcs.payload_hash(
                {
                    "sourceSystem": env.source_system,
                    "sourceEventType": env.source_event_type,
                    "sourceKey": env.source_key,
                    "operation": env.operation,
                    "payload": {} if env.is_delete else env.payload,
                }
            )
            if expected != env.payload_hash:
                out.append(
                    Violation(
                        "DQ-003",
                        SEVERITY_ERROR,
                        "payloadHash 与重算值不一致（载荷被改过或字段顺序不一致）",
                        {"declared": env.payload_hash, "computed": expected},
                    )
                )

        if env.event_time:
            if env.event_time > now + timedelta(seconds=self.limits.max_future_skew_s):
                out.append(
                    Violation(
                        "DQ-004",
                        SEVERITY_ERROR,
                        "eventTime 超前于平台时钟，拒绝入湖（防分区爆炸）",
                        {
                            "eventTime": env.event_time.isoformat(),
                            "now": now.isoformat(),
                            "skewLimitS": self.limits.max_future_skew_s,
                        },
                    )
                )
            elif env.event_time < now - timedelta(days=self.limits.max_event_age_days):
                out.append(
                    Violation(
                        "DQ-005",
                        SEVERITY_WARN,
                        "eventTime 早于保留窗口，仍入 Bronze 但不参与增量重算",
                        {"eventTime": env.event_time.isoformat()},
                    )
                )

        if source.plate_column:
            value = env.payload.get(source.plate_column)
            if value is None or (isinstance(value, str) and not value.strip()):
                out.append(
                    Violation(
                        "DQ-006",
                        SEVERITY_WARN,
                        f"注册表声明的车牌列 {source.plate_column} 为空",
                        {"payloadKeys": len(env.payload)},
                    )
                )

        if source.point_uuid_columns and not env.point_uuid:
            out.append(
                Violation(
                    "DQ-007",
                    SEVERITY_WARN,
                    "轨迹来源缺少 pointUuid，回退 sourceKey 后可能影响轨迹排序",
                )
            )

        coord = _coordinate(env.payload)
        if coord is not None:
            lon, lat = coord
            if not (-180.0 <= lon <= 180.0 and -90.0 <= lat <= 90.0):
                out.append(
                    Violation(
                        "DQ-008",
                        SEVERITY_WARN,
                        "坐标超出合法范围",
                        {"lon": lon, "lat": lat},
                    )
                )

        if env.source_topic and env.source_topic != msg.topic:
            out.append(
                Violation(
                    "DQ-009",
                    SEVERITY_WARN,
                    "信封 sourceTopic 与实际主题不一致（可能是转投或配置错误）",
                    {"declared": env.source_topic, "actual": msg.topic},
                )
            )

        return out


def _coordinate(payload: Mapping[str, Any]) -> tuple[float, float] | None:
    lon = _first_number(payload, _COORD_KEYS["lon"])
    lat = _first_number(payload, _COORD_KEYS["lat"])
    if lon is None or lat is None:
        return None
    return lon, lat


def _first_number(payload: Mapping[str, Any], keys: tuple[str, ...]) -> float | None:
    for key in keys:
        value = payload.get(key)
        if value is None or value == "":
            continue
        try:
            return float(value)
        except (TypeError, ValueError):
            continue
    return None


def blocking(violations: list[Violation]) -> list[Violation]:
    return [v for v in violations if v.blocking]
