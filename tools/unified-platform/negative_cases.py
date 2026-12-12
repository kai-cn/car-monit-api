#!/usr/bin/env python3
"""负向样本的唯一来源：16 条非法事件 + 期望规则码。

为什么单独成文件
----------------
这批样本要被三方消费：Python 校验器（`validate_events.py`）、Java 契约运行时
（`unified-contract`）、Flink 归档作业（`flink-trail-archive`）。样本若只写在
`tests/test_contract_parity.py` 里，另外两侧就只能"照着抄一遍"，抄的那一刻起
三方对拍就退化成了"三份各自的期望值"——`e008_delete_payload` 那条 E006 的偏差
就是这么漏掉的。

所以：样本与期望码定义在这里，pytest 直接 import，Java/Flink 侧读
`contracts/unified-platform/examples/negative-cases.jsonl`（由本文件 `dump()` 生成，
不要手改：`python3 tools/unified-platform/negative_cases.py`）。

约定
----
`expected` 是**该事件应当报出的全部信封规则码**（E/V/T/H/P），顺序无关。
S 组（JSON Schema）不在此列：三方用的是同一份生成 schema，Java 运行时按设计不做
Schema 校验（零依赖装不下 Draft 2020-12），比进来只会引入假差异。
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
EXAMPLES = REPO_ROOT / "contracts" / "unified-platform" / "examples"
FIXTURE = EXAMPLES / "negative-cases.jsonl"

import jcs  # noqa: E402  （同目录模块，放在常量之后便于脚本单独执行）

_DROP = object()


def golden_examples() -> list[dict[str, Any]]:
    files = sorted(EXAMPLES.glob("*.json"))
    if not files:
        raise RuntimeError(f"未找到 golden 样本：{EXAMPLES}")
    return [json.loads(path.read_text(encoding="utf-8")) for path in files]


def base_event() -> dict[str, Any]:
    """所有负向样本的基线：固定成 GantryCapture，避免样本顺序变化导致断言漂移。"""

    event = dict(golden_examples()[0])
    event["sourceSystem"] = "HUAWEI_IOTDA"
    event["sourceEventType"] = "GantryCapture"
    event["eventId"] = "IOTDA:GantryCapture:SAMPLE-0001"
    event["sourceKey"] = "SAMPLE-0001"
    event["payload"] = {
        "big_id": "SAMPLE-0001",
        "platenumber": "赣B21E85",
        "snapshottime": "2026-12-11 10:20:30",
    }
    event["payloadHash"] = jcs.payload_hash(event)
    return event


def mutate(**changes: Any) -> dict[str, Any]:
    """在基线上改字段；除非显式改了 payloadHash，否则重算，保证只暴露"想测的那一条"。"""

    event = base_event()
    for key, value in changes.items():
        if value is _DROP:
            event.pop(key, None)
        else:
            event[key] = value
    if "payloadHash" not in changes:
        event["payloadHash"] = jcs.payload_hash(event)
    return event


NEGATIVE_CASES: list[tuple[str, dict[str, Any], list[str]]] = [
    ("e001_event_id_format", mutate(eventId="no-colons"), ["E001"]),
    ("e002_prefix_mismatch", mutate(eventId="GPS_PLATFORM:GantryCapture:SAMPLE-0001"), ["E002"]),
    ("e003_type_mismatch", mutate(eventId="IOTDA:StationCapture:SAMPLE-0001"), ["E003"]),
    ("e004_payload_type", mutate(payload="not-an-object"), ["E004", "E005"]),
    ("e005_missing_pk", mutate(payload={"other": "x"}), ["E005"]),
    ("e006_source_key", mutate(sourceKey="WRONG"), ["E006"]),
    ("e007_operation", mutate(operation="UPSERT"), ["E007"]),
    # DELETE 不参与主键推导，因此这里只有"能力不支持 + payload 非空"，没有 E006
    ("e008_delete_payload", mutate(operation="DELETE", payload={"big_id": "x"}), ["E007", "E008"]),
    ("v001_unknown_quality", mutate(versionQuality="ORDERED"), ["V001"]),
    ("v002_ordered_quality", mutate(sourceVersion="v1", versionQuality="SOURCE_VERSION_UNKNOWN"), ["V002"]),
    ("t001_unknown_tz", mutate(sourceTimeZone="Mars/Olympus"), ["T001"]),
    ("t002_bad_event_time", mutate(eventTime="not-a-time"), ["T002"]),
    ("t003_bad_ingest_time", mutate(ingestTime="2026-12-11"), ["T003"]),
    ("t004_clock_skew", mutate(eventTime="2026-12-11T10:30:00+08:00", ingestTime="2026-12-11T10:20:00+08:00"), ["T004"]),
    ("t006_business_date", mutate(businessDate="2020-01-01"), ["T006"]),
    ("h002_hash_mismatch", mutate(payloadHash="sha256:deadbeef"), ["H002"]),
]


def dump(path: Path = FIXTURE) -> Path:
    """把样本写成 NDJSON：一行一个 {name, expectedCodes, event}。"""

    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        json.dumps({"name": name, "expectedCodes": expected, "event": event},
                   ensure_ascii=False, sort_keys=True)
        for name, event, expected in NEGATIVE_CASES
    ]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


if __name__ == "__main__":
    written = dump()
    print(f"{len(NEGATIVE_CASES)} 条负向样本 -> {written.relative_to(REPO_ROOT)}")
