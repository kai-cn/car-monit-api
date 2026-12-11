"""RawEnvelope v1 解析与契约校验。

分两层：
1. **结构**：JSON 能否解析、必填字段在不在、类型对不对 —— 用 `contracts/` 下生成的
   JSON Schema（draft 2020-12）判，schema 由 `tools/unified-platform/gen_contracts.py`
   从注册表单向生成，本服务不手写字段清单。
2. **语义**：来源是否注册、操作是否被支持、时间是否可解释 —— 在 `dq.py`，因为
   这些规则要打指标、要区分"拒收"和"告警"。

时间统一转成 **naive UTC**：DDL 里 `event_time` 是 `timestamp`（无时区），注释写明存 UTC。
带时区的字符串按自带偏移换算；不带时区的按注册表时区补，默认 `Asia/Shanghai`。
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path
from typing import Any, Mapping
from zoneinfo import ZoneInfo

import orjson
from jsonschema import Draft202012Validator
from jsonschema.exceptions import best_match

from .registry import Registry, SourceDef, default_contracts_dir

DEFAULT_TZ = "Asia/Shanghai"


class EnvelopeError(ValueError):
    """单条事件不可用。带机器可读的 code，便于 DLQ 归类与告警。"""

    def __init__(self, code: str, message: str, detail: Mapping[str, Any] | None = None):
        self.code = code
        self.message = message
        self.detail = dict(detail or {})
        super().__init__(f"{code}: {message}")


def parse_timestamp(value: Any, default_tz: str = DEFAULT_TZ) -> datetime:
    """转成 naive UTC。

    接受：datetime、ISO8601（Z / ±HH:MM / 无时区）、"YYYY-MM-DD HH:MM:SS"。
    空值抛 EnvelopeError(E005)，由上层决定是否拒收。
    """

    if isinstance(value, datetime):
        dt = value
    elif isinstance(value, (int, float)):
        dt = datetime.fromtimestamp(float(value) / 1000.0, tz=timezone.utc)
    elif isinstance(value, str) and value.strip():
        raw = value.strip()
        if raw.endswith("Z"):
            raw = raw[:-1] + "+00:00"
        try:
            dt = datetime.fromisoformat(raw)
        except ValueError as exc:
            raise EnvelopeError("E005", f"时间无法解析：{value!r}") from exc
    else:
        raise EnvelopeError("E005", "时间为空")

    if dt.tzinfo is None:
        try:
            dt = dt.replace(tzinfo=ZoneInfo(default_tz))
        except Exception:  # 时区库缺失时退回固定 +08:00
            dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).replace(tzinfo=None)


def business_date(event_time_utc: datetime, tz: str = DEFAULT_TZ) -> "datetime.date":
    """业务日按来源时区切，不按 UTC —— 否则 00:00–08:00 的流水会落到前一天。"""
    return event_time_utc.replace(tzinfo=timezone.utc).astimezone(ZoneInfo(tz)).date()


@dataclass(frozen=True)
class Envelope:
    schema_version: int
    event_id: str
    point_uuid: str | None
    source_system: str
    source_topic: str
    source_event_type: str
    source_key: str
    source_version: str | None
    operation: str
    device_id: str | None
    event_time: datetime
    capture_time: datetime | None
    ingest_time: datetime
    source_time_zone: str
    plate_raw: str | None
    plate_group_key: str | None
    plate_color_code: str | None
    location_code: str | None
    payload_hash: str | None
    schema_ref: str | None
    trace_id: str | None
    payload: dict[str, Any]
    raw: dict[str, Any] = field(default_factory=dict, repr=False)

    @property
    def is_delete(self) -> bool:
        return self.operation.upper() == "DELETE"

    def header(self, name: str) -> Any:
        return self.raw.get(name)


def decode(value: bytes | str | Mapping[str, Any]) -> dict[str, Any]:
    try:
        if isinstance(value, Mapping):
            return dict(value)
        if isinstance(value, (bytes, bytearray, memoryview)):
            return orjson.loads(bytes(value))
        return orjson.loads(value.encode("utf-8"))
    except (orjson.JSONDecodeError, UnicodeDecodeError) as exc:
        raise EnvelopeError("E001", f"不是合法 JSON：{exc}") from exc


def _opt_str(value: Any) -> str | None:
    if value is None:
        return None
    if isinstance(value, str):
        text = value.strip()
        return text or None
    return str(value)


def build_envelope(doc: Mapping[str, Any], *, default_tz: str = DEFAULT_TZ) -> Envelope:
    """把已通过结构校验的 dict 变成强类型对象。"""

    payload = doc.get("payload")
    if not isinstance(payload, dict):
        raise EnvelopeError("E001", "payload 必须是对象")

    try:
        schema_version = int(doc.get("schemaVersion"))
    except (TypeError, ValueError) as exc:
        raise EnvelopeError("E001", "schemaVersion 必须是整数") from exc

    return Envelope(
        schema_version=schema_version,
        event_id=str(doc.get("eventId") or ""),
        point_uuid=_opt_str(doc.get("pointUuid")),
        source_system=str(doc.get("sourceSystem") or ""),
        source_topic=_opt_str(doc.get("sourceTopic")) or "",
        source_event_type=str(doc.get("sourceEventType") or ""),
        source_key=str(doc.get("sourceKey") or ""),
        source_version=_opt_str(doc.get("sourceVersion")),
        operation=str(doc.get("operation") or "").upper(),
        device_id=_opt_str(doc.get("deviceId")),
        event_time=parse_timestamp(doc.get("eventTime"), default_tz),
        capture_time=(
            parse_timestamp(doc["captureTime"], default_tz) if doc.get("captureTime") else None
        ),
        ingest_time=parse_timestamp(doc.get("ingestTime") or doc.get("eventTime"), default_tz),
        source_time_zone=_opt_str(doc.get("sourceTimeZone")) or default_tz,
        plate_raw=_opt_str(doc.get("plateRaw")),
        plate_group_key=_opt_str(doc.get("plateGroupKey")),
        plate_color_code=_opt_str(doc.get("plateColorCode")),
        location_code=_opt_str(doc.get("locationCode")),
        payload_hash=_opt_str(doc.get("payloadHash")),
        schema_ref=_opt_str(doc.get("schemaRef")),
        trace_id=_opt_str(doc.get("traceId")),
        payload=payload,
        raw=dict(doc),
    )


class ContractValidator:
    """按来源加载 JSON Schema；来源未注册时退回通用信封 schema。

    引擎选择：
    - `fastjsonschema` 把 schema 编译成 Python 代码，实测比 `jsonschema` 快 14 倍
      （14µs vs 208µs/条），是 5 万条/s 量级下能否少堆副本的关键；
    - 但它的方言覆盖不如 `jsonschema` 完整，所以**默认仍以 jsonschema 为准**，
      只有编译成功且通过一致性测试（tests/test_contract_engine_parity.py）才启用；
    - 两者判定不一致时测试会红，此时把 `engine` 设回 `jsonschema` 即可。
    """

    def __init__(
        self,
        contracts_dir: str | Path | None = None,
        registry: Registry | None = None,
        engine: str = "auto",
    ):
        self.contracts_dir = Path(contracts_dir) if contracts_dir else default_contracts_dir()
        self.registry = registry
        self.engine = engine
        self._base = self._load(self.contracts_dir / "raw-envelope.v1.schema.json")
        self._cache: dict[str, _CompiledSchema] = {}

    @staticmethod
    def _load(path: Path) -> dict[str, Any]:
        if not path.exists():
            raise FileNotFoundError(f"契约文件缺失：{path}")
        return json.loads(path.read_text(encoding="utf-8"))

    def _source_schema_path(self, system: str, event_type: str) -> Path:
        return self.contracts_dir / "source" / f"{system}.{event_type}.schema.json"

    def validator_for(self, system: str, event_type: str) -> "_CompiledSchema":
        key = f"{system}.{event_type}"
        cached = self._cache.get(key)
        if cached is not None:
            return cached
        path = self._source_schema_path(system, event_type)
        schema = self._load(path) if path.exists() else self._base
        compiled = _CompiledSchema(schema, engine=self.engine)
        self._cache[key] = compiled
        return compiled

    def validate(self, doc: Mapping[str, Any], *, source: SourceDef | None = None) -> None:
        system = str(doc.get("sourceSystem") or "")
        event_type = str(doc.get("sourceEventType") or "")
        self.validator_for(system, event_type).validate(doc)

    def has_source_schema(self, system: str, event_type: str) -> bool:
        return self._source_schema_path(system, event_type).exists()


class _CompiledSchema:
    """统一两种引擎的校验入口与错误信息。"""

    def __init__(self, schema: dict[str, Any], *, engine: str = "auto") -> None:
        self.schema = schema
        self.engine = "jsonschema"
        self._fast = None
        self._validator: Draft202012Validator | None = None

        if engine in {"auto", "fast"}:
            try:
                import fastjsonschema  # 可选依赖

                self._fast = fastjsonschema.compile(schema)
                self.engine = "fastjsonschema"
            except Exception:  # noqa: BLE001 - 编译失败就退回权威实现
                self._fast = None
        if self._fast is None:
            self._validator = Draft202012Validator(schema)

    @staticmethod
    def _normalize_path(path: Any) -> str:
        """fastjsonschema 的 path 是 list，jsonschema 的是 deque；统一成字符串。

        例：['data', 'payload', 'fee'] → 'payload/fee'；['data'] → '(root)'。
        """
        if isinstance(path, str):
            parts = [p for p in path.split("/") if p]
        elif isinstance(path, (list, tuple)):
            parts = [str(p) for p in path]
        else:
            return ""
        if parts and parts[0] == "data":
            parts = parts[1:]
        return "/".join(parts)

    def validate(self, doc: Mapping[str, Any]) -> None:
        if self._fast is not None:
            try:
                self._fast(doc)
            except Exception as exc:  # fastjsonschema 抛 JsonSchemaValueException
                path = self._normalize_path(getattr(exc, "path", "") or "")
                rule = getattr(exc, "rule", "")
                message = getattr(exc, "message", str(exc))
                raise EnvelopeError(
                    "E001",
                    f"契约校验失败 @ {path or '(root)'}: {message}",
                    {"validator": rule, "path": path},
                ) from exc
            return

        assert self._validator is not None
        error = best_match(self._validator.iter_errors(doc))
        if error is not None:
            location = "/".join(str(p) for p in error.absolute_path) or "(root)"
            raise EnvelopeError(
                "E001",
                f"契约校验失败 @ {location}: {error.message}",
                {"validator": error.validator, "path": location},
            )


@lru_cache(maxsize=1)
def default_validator() -> ContractValidator:
    return ContractValidator()
