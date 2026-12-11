"""fastjsonschema 与 jsonschema 的契约判定一致性门禁。

背景：服务端默认走 fastjsonschema（实测 14µs/条，jsonschema 约 208µs/条），
但两者方言覆盖与异常结构不同（fast 的 path 是 list，jsonschema 是 deque）。
曾因把 path 当字符串处理，导致 4 个契约用例与 2 个 DLQ 用例变红。

本测试要求：同一份事件，两种引擎必须给出相同的 accept/reject 判定与错误码。
若任一用例不一致，必须把 ContractValidator 的 engine 退回 "jsonschema"。
"""

from __future__ import annotations

import copy
from typing import Any

import pytest

from lakehouse.envelope import ContractValidator, EnvelopeError
from lakehouse.registry import load_registry

from .conftest import base_event


def _validator(engine: str) -> ContractValidator:
    return ContractValidator(registry=load_registry(), engine=engine)


def _judge(validator: ContractValidator, doc: dict[str, Any]) -> tuple[bool, str]:
    """返回 (是否通过, 错误码)；只比较对外可见的判定，不比较内部路径文本。"""

    try:
        validator.validate(doc)
    except EnvelopeError as exc:
        return False, exc.code
    return True, ""


def _without(doc: dict[str, Any], key: str) -> dict[str, Any]:
    clone = copy.deepcopy(doc)
    clone.pop(key, None)
    return clone


def _empty_payload(doc: dict[str, Any]) -> dict[str, Any]:
    clone = copy.deepcopy(doc)
    clone["payload"] = {}
    return clone


def _cases() -> list[tuple[str, dict[str, Any], bool]]:
    """(名称, 事件, 期望是否通过)。base_event 会自动重算 payloadHash。"""

    return [
        ("golden_gantry_capture", base_event(), True),
        ("missing_event_id", _without(base_event(), "eventId"), False),
        ("missing_source_key", _without(base_event(), "sourceKey"), False),
        ("bad_source_system", base_event(sourceSystem="GHOST", sourceEventType="Nope"), False),
        ("bad_operation", base_event(operation="UPSERT"), False),
        ("payload_wrong_type", base_event(payload=[1, 2, 3]), False),
        ("insert_empty_payload", _empty_payload(base_event()), False),
        ("payload_missing_primary_key", base_event(payload={"other": "x"}), False),
        (
            "delete_empty_payload_via_base_schema",
            base_event(
                sourceSystem="HUAWEI_IOTDA",
                sourceEventType="__unregistered__",
                operation="DELETE",
                payload={},
            ),
            True,
        ),
        (
            "delete_nonempty_payload_via_base_schema",
            base_event(
                sourceSystem="HUAWEI_IOTDA",
                sourceEventType="__unregistered__",
                operation="DELETE",
                payload={"big_id": "SAMPLE-0001"},
            ),
            False,
        ),
    ]


@pytest.mark.parametrize("name,event,expected", _cases(), ids=lambda v: v if isinstance(v, str) else "")
def test_engines_agree(name: str, event: dict[str, Any], expected: bool) -> None:
    fast = _validator("fast")
    authoritative = _validator("jsonschema")

    fast_result = _judge(fast, event)
    authoritative_result = _judge(authoritative, event)

    assert fast_result == authoritative_result, (
        f"{name}: fast={fast_result}, jsonschema={authoritative_result}"
    )
    assert authoritative_result[0] is expected, (
        f"{name}: 权威判定 {authoritative_result} 与期望 {expected} 不符"
    )
    if not expected:
        assert authoritative_result[1] == "E001", f"{name}: 契约失败必须是 E001"


def test_fast_engine_is_really_active() -> None:
    """若这条失败，说明 fastjsonschema 未生效，parity 测试失去意义。"""

    pytest.importorskip("fastjsonschema")
    validator = _validator("fast")
    compiled = validator.validator_for("HUAWEI_IOTDA", "GantryCapture")
    assert compiled.engine == "fastjsonschema"


def test_all_registered_sources_agree() -> None:
    """遍历注册表全部来源，避免只覆盖单一 schema。"""

    fast = _validator("fast")
    authoritative = _validator("jsonschema")
    for source in load_registry():
        event = base_event(
            sourceSystem=source.source_system,
            sourceEventType=source.source_event_type,
        )
        assert _judge(fast, event) == _judge(authoritative, event), source.key
