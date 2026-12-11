#!/usr/bin/env python3
"""从来源注册表生成事件契约（JSON Schema + golden 样本）。

输入：docs/unified-platform/appendix/D-来源注册表.json（唯一事实源）
输出：contracts/unified-platform/
        json-schema/raw-envelope.v1.schema.json
        json-schema/standard-event.v1.schema.json
        json-schema/source/<sourceSystem>.<sourceEventType>.schema.json
        examples/<sourceSystem>.<sourceEventType>.json
        index.json          （产物清单 + sha256，供 CI 检测漂移）

设计约束
--------
1. **单向生成**：Schema 是派生产物，不手改；改契约先改注册表。
2. **可复现**：同样的注册表必须生成逐字节相同的产物，`--check` 用于 CI 漂移检测。
3. **不臆造**：样本只填注册表明确声明的字段（主键/业务时间/车牌/方向），
   其余留空并在 `_note` 里说明，避免把猜测当契约。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

import jcs  # noqa: E402

REGISTRY = Path("docs/unified-platform/appendix/D-来源注册表.json")
OUT_DIR = Path("contracts/unified-platform")

SCHEMA_VERSION = 1
SOURCE_SYSTEMS = (
    "HUAWEI_IOTDA",
    "ETC_CENTER",
    "WEIGH_PLATFORM",
    "SERVICE_AREA",
    "GPS_PLATFORM",
    "INCIDENT_PLATFORM",
    "DEVICE_PLATFORM",
    "IMAGE_GATEWAY",
)

# 02 §2 统一信封
ENVELOPE_REQUIRED = [
    "schemaVersion",
    "eventId",
    "sourceSystem",
    "sourceEventType",
    "sourceKey",
    "operation",
    "eventTime",
    "ingestTime",
    "payload",
]

# 02 §3 StandardEvent：全部字段必须出现，可空字段显式 null
STANDARD_FIELDS: dict[str, dict[str, Any]] = {
    "eventId": {"type": "string", "minLength": 3},
    "pointUuid": {"type": ["string", "null"]},
    "eventType": {"type": "string", "minLength": 3},
    "sourceSystem": {"enum": list(SOURCE_SYSTEMS)},
    "sourceEventType": {"type": "string", "minLength": 1},
    "sourcePrimaryKey": {"type": "string", "minLength": 1},
    "sourceVersion": {"type": ["string", "null"]},
    "versionQuality": {"enum": ["ORDERED", "SOURCE_VERSION_UNKNOWN"]},
    "eventTime": {"type": "string", "format": "date-time"},
    "ingestTime": {"type": "string", "format": "date-time"},
    "businessDate": {"type": "string", "format": "date"},
    "sourceTimeZone": {"type": "string", "minLength": 1},
    "plateGroupKey": {"type": ["string", "null"]},
    "plateToken": {"type": ["string", "null"], "pattern": "^hmac:v[0-9]+:[A-Za-z0-9_-]+$"},
    "plateColorCode": {"type": ["string", "null"]},
    "vehicleTypeCode": {"type": ["string", "null"]},
    "deviceId": {"type": ["string", "null"]},
    "facilityType": {"type": ["string", "null"]},
    "facilityId": {"type": ["string", "null"]},
    "facilityCode": {"type": ["string", "null"]},
    "roadCode": {"type": ["string", "null"]},
    "sectionCode": {"type": ["string", "null"]},
    "organizationCode": {"type": ["string", "null"]},
    "laneCode": {"type": ["string", "null"]},
    "travelDirection": {"enum": ["UP", "DOWN", "UNKNOWN"]},
    "passageDirection": {"enum": ["ENTRY", "EXIT", "NONE", "UNKNOWN"]},
    "longitude": {"type": ["number", "null"], "minimum": -180, "maximum": 180},
    "latitude": {"type": ["number", "null"], "minimum": -90, "maximum": 90},
    "coordinateSystem": {"enum": ["WGS84"]},
    "sourceCoordinateSystem": {"enum": ["WGS84", "GCJ02", "BD09", "UNKNOWN"]},
    "pileNo": {"type": ["string", "null"]},
    "weightKg": {"type": ["integer", "null"], "minimum": 0},
    "feeAmountFen": {"type": ["integer", "null"]},
    "imageId": {"type": ["string", "null"]},
    "qualityFlags": {"type": "array", "items": {"type": "string"}, "uniqueItems": True},
    "dimensionVersion": {"type": "string", "format": "date-time"},
    "schemaVersion": {"const": SCHEMA_VERSION},
    "rawRef": {"type": ["string", "null"], "pattern": "^bronze://"},
}


# --------------------------------------------------------------------------
# Schema 构造
# --------------------------------------------------------------------------


def envelope_schema() -> dict[str, Any]:
    return {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$id": "https://car-monit-api/contracts/unified-platform/raw-envelope.v1.schema.json",
        "title": "RawEnvelope v1",
        "description": "02 §2 统一信封。生产者写入 Kafka 前必须满足；Archive 落 Bronze 时原样保留。",
        "type": "object",
        "additionalProperties": True,
        "required": ENVELOPE_REQUIRED,
        "properties": {
            "schemaVersion": {"const": SCHEMA_VERSION},
            "eventId": {
                "type": "string",
                "pattern": r"^(IOTDA|[A-Z][A-Z0-9_]*):[A-Za-z][A-Za-z0-9_]*:\S+$",
                "description": "IoTDA 沿用 IOTDA:{stateType}:{sourceKey}；新源 {sourceSystem}:{sourceEventType}:{sourceKey}",
            },
            "pointUuid": {"type": ["string", "null"]},
            "sourceSystem": {"enum": list(SOURCE_SYSTEMS)},
            "sourceTopic": {"type": ["string", "null"]},
            "sourceEventType": {"type": "string", "minLength": 1},
            "sourceKey": {"type": "string", "minLength": 1},
            "sourceVersion": {"type": ["string", "null"]},
            "versionQuality": {"enum": ["ORDERED", "SOURCE_VERSION_UNKNOWN"]},
            "operation": {"enum": ["INSERT", "UPDATE", "DELETE", "SNAPSHOT", "REPAIR"]},
            "deviceId": {"type": ["string", "null"]},
            "eventTime": {"type": "string", "format": "date-time"},
            "captureTime": {"type": ["string", "null"]},
            "ingestTime": {"type": "string", "format": "date-time"},
            "sourceTimeZone": {"type": "string"},
            "plateRaw": {"type": ["string", "null"]},
            "plateGroupKey": {"type": ["string", "null"]},
            "plateColorCode": {"type": ["string", "null"]},
            "locationCode": {"type": ["string", "null"]},
            "payloadHash": {"type": ["string", "null"], "pattern": "^sha256:[0-9a-f]{64}$"},
            "schemaRef": {"type": ["string", "null"]},
            "traceId": {"type": ["string", "null"]},
            "payload": {"type": "object"},
        },
        "allOf": [
            {
                "description": "DELETE 的 payload 必须为空对象；业务键仍在信封上参与哈希",
                "if": {"properties": {"operation": {"const": "DELETE"}}},
                "then": {"properties": {"payload": {"maxProperties": 0}}},
            },
            {
                "description": "有 sourceVersion 必须 ORDERED，无版本必须 SOURCE_VERSION_UNKNOWN",
                "if": {"properties": {"sourceVersion": {"type": "null"}}},
                "then": {"properties": {"versionQuality": {"const": "SOURCE_VERSION_UNKNOWN"}}},
            },
        ],
    }


def standard_event_schema() -> dict[str, Any]:
    return {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$id": "https://car-monit-api/contracts/unified-platform/standard-event.v1.schema.json",
        "title": "StandardEvent v1",
        "description": "02 §3 标准化事件。Silver 层契约；字段必须全部出现，缺失用 null。",
        "type": "object",
        "additionalProperties": False,
        "required": list(STANDARD_FIELDS),
        "properties": STANDARD_FIELDS,
    }


def source_schema(src: dict[str, Any]) -> dict[str, Any]:
    system = src["sourceSystem"]
    event_type = src["sourceEventType"]
    ops = src["operations"]["supported"]
    pk_cols = src["primaryKey"]["columns"]
    name = f"{system}.{event_type}"

    # 内联信封而不是 $ref 外部文件：产物自包含，消费方（Java/Go/Python）
    # 无需解析相对路径，也不会因 $id 是 URL 而触发联网取 schema。
    envelope = envelope_schema()
    envelope.pop("$schema", None)
    envelope.pop("$id", None)

    return {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$id": f"https://car-monit-api/contracts/unified-platform/source/{name}.schema.json",
        "title": f"RawEnvelope v1 — {name}",
        "description": (
            f"{src.get('owner', '')} 来源；标准事件类型 {src['eventType']}；"
            f"ODS 表 {src.get('odsTable') or '无（仅湖仓）'}。"
        ),
        "$defs": {"envelope": envelope},
        "allOf": [
            {"$ref": "#/$defs/envelope"},
            {
                # DELETE 的 payload 按 02 §2.1 必须为空对象，此时不能再要求主键列，
                # 否则"删除事件"永远过不了契约。非 DELETE 才校验主键列。
                "description": "非 DELETE 事件 payload 必须含主键列（构造 sourceKey 所需）",
                "if": {
                    "properties": {"operation": {"enum": [op for op in ops if op != "DELETE"]}},
                    "required": ["operation"],
                },
                "then": {"properties": {"payload": {"required": pk_cols}}},
            },
        ],
        "properties": {
            "sourceSystem": {"const": system},
            "sourceEventType": {"const": event_type},
            "operation": {"enum": ops},
        },
        "x-registry": {
            "eventType": src["eventType"],
            "businessTimeColumn": src["businessTime"]["column"],
            "timezone": src["businessTime"]["timezone"],
            "plateColumn": src["plate"]["column"],
            "primaryKey": pk_cols,
            "primaryKeyFallback": src["primaryKey"].get("fallback", []),
            "pointUuid": src["primaryKey"].get("pointUuid", []),
            "facilityType": src["facility"]["type"],
            "directionFields": src["direction"]["fields"],
            "retentionDays": src["retentionDays"],
            "maxLatencyMinutes": src["sla"]["maxLatencyMinutes"],
            "unsupportedOperations": [
                op
                for op in ("INSERT", "UPDATE", "DELETE", "SNAPSHOT", "REPAIR")
                if op not in ops
            ],
        },
    }


def golden_sample(src: dict[str, Any]) -> dict[str, Any]:
    """构造最小合法信封。

    只填注册表声明的字段；未声明的业务字段一律不编造，用 `_note` 标注，
    防止下游把样例当完整业务契约。
    """
    system = src["sourceSystem"]
    event_type = src["sourceEventType"]
    pk_cols = src["primaryKey"]["columns"]
    time_col = src["businessTime"]["column"]
    plate_col = src["plate"]["column"]
    tz = src["businessTime"]["timezone"]

    sample_key = "SAMPLE-0001"
    # IoTDA 沿用历史别名；其余用 sourceSystem 全名
    prefix = "IOTDA" if system == "HUAWEI_IOTDA" else system
    event_id = f"{prefix}:{event_type}:{sample_key}"

    payload: dict[str, Any] = {}
    for col in pk_cols:
        payload[col] = sample_key if col == pk_cols[0] else "SAMPLE-0001-SUB"
    payload[time_col] = "2026-12-11 10:20:30"
    if plate_col:
        payload[plate_col] = "赣B21E85"
    for col in src["direction"]["fields"]:
        payload.setdefault(col, "0")

    # 02 §2：单列主键直接取值；多列按 k1=v1|k2=v2 字典序编码
    encoding = src["primaryKey"].get("encoding", "raw")
    if len(pk_cols) == 1 and encoding == "raw":
        source_key = str(payload[pk_cols[0]])
    else:
        source_key = "|".join(f"{c}={payload[c]}" for c in sorted(pk_cols))

    event = {
        "schemaVersion": SCHEMA_VERSION,
        "eventId": event_id,
        "pointUuid": sample_key,
        "sourceSystem": system,
        "sourceTopic": src["transport"]["topic"],
        "sourceEventType": event_type,
        "sourceKey": source_key,
        "sourceVersion": None,
        "versionQuality": "SOURCE_VERSION_UNKNOWN",
        "operation": src["operations"]["supported"][0],
        "deviceId": "SAMPLE-DEVICE",
        "eventTime": "2026-12-11T02:20:30.000Z",
        "captureTime": "2026-12-11T10:20:30+08:00",
        "ingestTime": "2026-12-11T02:20:31.120Z",
        "sourceTimeZone": tz,
        "plateRaw": None,
        "plateGroupKey": "赣B21E85" if plate_col else None,
        "plateColorCode": "0",
        "locationCode": None,
        "schemaRef": src["schemaRef"],
        "traceId": "sample-trace",
        "payload": payload,
    }
    event["payloadHash"] = jcs.payload_hash(event)
    return event


# --------------------------------------------------------------------------
# 生成与漂移检测
# --------------------------------------------------------------------------


def dump(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=False) + "\n"


CONTRACTS_README = """# 事件契约（生成产物，请勿手改）

本目录由 `tools/unified-platform/gen_contracts.py` 从
`docs/unified-platform/appendix/D-来源注册表.json` 生成。

## 改契约的正确顺序

1. 改注册表（`D-来源注册表.json`）或 `02-统一事件模型与湖仓数据契约.md`
2. 重新生成：`python3 tools/unified-platform/gen_contracts.py`
3. 跑校验：`python3 tools/unified-platform/validate_events.py --selftest`
4. 提交注册表与产物；CI 会用 `--check` 拦截"改了注册表没重新生成"

直接改本目录下的 JSON 会在下一次生成时被覆盖，且 CI 漂移检测会失败。

## 目录

| 路径 | 内容 |
|---|---|
| `json-schema/raw-envelope.v1.schema.json` | 02 §2 统一信封，所有来源共用 |
| `json-schema/standard-event.v1.schema.json` | 02 §3 StandardEvent，Silver 层契约 |
| `json-schema/source/<系统>.<事件>.schema.json` | 单来源约束：sourceSystem/sourceEventType 常量、允许的 operation、payload 必含主键列 |
| `examples/<系统>.<事件>.json` | golden 最小样本，用于生产者自测与消费者回归 |
| `index.json` | 来源清单与产物索引 |
| `MANIFEST.sha256` | 产物指纹，用于发现未提交的重新生成 |

## 关于 examples

样本**只填注册表明确声明的字段**（主键、业务时间、车牌、方向），
其余业务字段没有编造。它用于验证"信封结构 + 注册表约束"，
不代表完整业务报文，也不得作为字段全集反推给上游。

真实字段全集以各来源的 ODS DDL 与原始报文为准，见
`docs/unified-platform/appendix/B-字段映射与兼容矩阵.csv`。
"""


def build(registry_path: Path) -> dict[Path, str]:
    registry = json.loads(registry_path.read_text(encoding="utf-8"))
    files: dict[Path, str] = {}

    files[OUT_DIR / "json-schema" / "raw-envelope.v1.schema.json"] = dump(envelope_schema())
    files[OUT_DIR / "json-schema" / "standard-event.v1.schema.json"] = dump(
        standard_event_schema()
    )

    index_sources = []
    for src in registry["sources"]:
        name = f"{src['sourceSystem']}.{src['sourceEventType']}"
        files[OUT_DIR / "json-schema" / "source" / f"{name}.schema.json"] = dump(
            source_schema(src)
        )
        files[OUT_DIR / "examples" / f"{name}.json"] = dump(golden_sample(src))
        index_sources.append(
            {
                "name": name,
                "sourceSystem": src["sourceSystem"],
                "sourceEventType": src["sourceEventType"],
                "eventType": src["eventType"],
                "odsTable": src.get("odsTable"),
                "operations": src["operations"]["supported"],
                "schema": f"json-schema/source/{name}.schema.json",
                "example": f"examples/{name}.json",
            }
        )

    index = {
        "generator": "tools/unified-platform/gen_contracts.py",
        "source": str(registry_path).replace("\\", "/"),
        "registryVersion": registry["version"],
        "tenant": registry["tenant"],
        "schemaVersion": SCHEMA_VERSION,
        "count": len(index_sources),
        "sources": index_sources,
    }
    files[OUT_DIR / "index.json"] = dump(index)

    files[OUT_DIR / "README.md"] = CONTRACTS_README

    # 产物指纹：CI 用它判断生成结果是否与提交一致
    manifest = {
        str(p.relative_to(OUT_DIR)).replace("\\", "/"): hashlib.sha256(
            content.encode("utf-8")
        ).hexdigest()
        for p, content in sorted(files.items())
    }
    files[OUT_DIR / "MANIFEST.sha256"] = "\n".join(
        f"{digest}  {name}" for name, digest in manifest.items()
    ) + "\n"
    return files


def main(argv: list[str] | None = None) -> int:
    global OUT_DIR
    parser = argparse.ArgumentParser(description="从来源注册表生成事件契约")
    parser.add_argument("--registry", default=str(REGISTRY))
    parser.add_argument("--out", default=str(OUT_DIR))
    parser.add_argument(
        "--check", action="store_true", help="只比对不写盘，有漂移则退出码 1"
    )
    args = parser.parse_args(argv)

    registry_path = Path(args.registry)
    if not registry_path.exists():
        print(f"注册表不存在: {registry_path}", file=sys.stderr)
        return 2

    OUT_DIR = Path(args.out)
    files = build(registry_path)

    if args.check:
        drifted = []
        for path, content in files.items():
            if not path.exists():
                drifted.append((path, "缺失"))
            elif path.read_text(encoding="utf-8") != content:
                drifted.append((path, "内容不一致"))
        for path, reason in drifted:
            print(f"DRIFT {path}: {reason}")
        if drifted:
            print(f"\n{len(drifted)} 个产物与注册表不一致，请重新生成并提交")
            return 1
        print(f"OK {len(files)} 个产物与注册表一致")
        return 0

    for path, content in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    print(f"生成 {len(files)} 个文件 -> {OUT_DIR}")
    for path in sorted(files):
        print(f"  {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
