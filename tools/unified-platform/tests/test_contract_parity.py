#!/usr/bin/env python3
"""契约运行时三方一致性门禁（T-12）：Python 权威实现 ↔ Java 运行时。

为什么要有这个文件
------------------
`payloadHash` 同时被三处消费：Kafka↔Bronze 对账、ES `REBUILD` 抽样、事件校验 H002。
Python 侧 `jcs.py` 是权威实现，Java 侧 `unified-contract` 是 API 与 Flink 共用的运行时。
两份实现只要在数字格式化或键排序上差一点，对账就会天天报差异，而差异原因藏在
浮点字面量里——两边的单测都绿，只有对账红。这类 bug 靠 code review 抓不住，只能对拍。

门禁内容
--------
1. RFC 8785 附录 B 的 20 个 IEEE-754 向量，两侧逐条一致；
2. 10,000 组确定性随机双精度，零差异；
3. 3,000 组嵌套结构（含中文、emoji、控制字符键），零差异；
4. 全部 golden 样本的 payloadHash 一致；
5. 16 个负向样本的"收/拒 + 规则码"逐例一致（只比信封规则 E/V/T/H/P，
   JSON Schema 的 S* 由生成 schema 的引擎负责，两侧用的是同一份 schema）；
6. **负向元测试**：故意给一对不一致的输入，断言比较器会失败——证明门禁不是空转。

运行
----
    PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 python3 -m pytest \
        tools/unified-platform/tests/test_contract_parity.py -q

需要 JDK 与 Maven；`unified-contract/target/classes` 不存在时会自动编译一次。
"""

from __future__ import annotations

import json
import random
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from typing import Any, Iterable

import pytest

REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "tools" / "unified-platform"))

import jcs  # noqa: E402
import validate_events  # noqa: E402

CONTRACT_CLASSES = REPO_ROOT / "unified-contract" / "target" / "classes"
MAIN_CLASS = "com.ruoyi.contract.cli.ParityCli"
REGISTRY = REPO_ROOT / "docs" / "unified-platform" / "appendix" / "D-来源注册表.json"
EXAMPLES = REPO_ROOT / "contracts" / "unified-platform" / "examples"

# 只比较信封规则：S* 属于 JSON Schema 结构校验，由同一份生成 schema 保证，
# Java 运行时零依赖装不下 Draft 2020-12 实现（边界见 EventValidator 类注释）。
ENVELOPE_PREFIXES = ("E", "V", "T", "H", "P")


def _ensure_java_built() -> None:
    """确保 Java 类已编译；只在首次调用时执行一次。"""

    if (CONTRACT_CLASSES / "com" / "ruoyi" / "contract" / "cli" / "ParityCli.class").exists():
        return
    if shutil.which("mvn") is None:
        pytest.skip("未找到 mvn，跳过 Java 侧对拍")
    completed = subprocess.run(
        ["mvn", "-B", "-ntp", "-q", "-pl", "unified-contract", "-DskipTests", "compile"],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=600,
    )
    if completed.returncode != 0:
        pytest.fail("契约模块编译失败：\n" + completed.stdout[-2000:] + completed.stderr[-2000:])


def _run_java(mode: str, payloads: Iterable[Any], registry: Path | None = None) -> list[dict[str, Any]]:
    """把一批 JSON 值喂给 Java CLI，返回逐行解析后的结果。"""

    _ensure_java_built()
    if shutil.which("java") is None:
        pytest.skip("未找到 java，跳过 Java 侧对拍")

    lines = [json.dumps(value, ensure_ascii=False) for value in payloads]
    command = ["java", "-cp", str(CONTRACT_CLASSES), MAIN_CLASS, mode]
    if registry is not None:
        command.extend(["--registry", str(registry)])
    completed = subprocess.run(
        command,
        input="\n".join(lines),
        capture_output=True,
        text=True,
        timeout=300,
    )
    if completed.returncode != 0:
        pytest.fail("Java CLI 退出码非 0：\n" + completed.stderr[-2000:])
    # 不能用 str.splitlines()：它会在 U+2028/U+2029 上也切分，而 JSON 字符串里
    # 这两个字符是合法内容（Java 侧按 \n 分行）。用 "\n" 切才与进程协议一致。
    output = [line for line in completed.stdout.split("\n") if line.strip()]
    if len(output) != len(lines):
        pytest.fail(f"Java 输出行数 {len(output)} 与输入 {len(lines)} 不一致")
    return [json.loads(line) for line in output]


def _canonical_pairs(values: list[Any]) -> list[tuple[str, str]]:
    """返回 (Python 规范化, Java 规范化) 列表。"""

    results = _run_java("canon", values)
    pairs = []
    for value, result in zip(values, results):
        if "canonical" not in result:
            pytest.fail(f"Java 未返回 canonical：{result}")
        pairs.append((jcs.canonicalize(value), result["canonical"]))
    return pairs


def _assert_all_equal(pairs: list[tuple[str, str]], label: str) -> None:
    """逐条比较；失败时只打印前 5 条，避免刷屏掩盖第一条真差异。"""

    bad = [(index, want, got) for index, (want, got) in enumerate(pairs) if want != got]
    assert not bad, (
        f"{label}: {len(bad)}/{len(pairs)} 条不一致\n"
        + "\n".join(f"  #{i} python={w!r} java={g!r}" for i, w, g in bad[:5])
    )


# ---------------------------------------------------------------------------
# 1. RFC 8785 数字向量
# ---------------------------------------------------------------------------

RFC_VECTORS = [
    (0x0000000000000000, "0"),
    (0x8000000000000000, "0"),
    (0x3FF0000000000000, "1"),
    (0x7FEFFFFFFFFFFFFF, "1.7976931348623157e+308"),
    (0x4340000000000000, "9007199254740992"),
    (0x4430000000000000, "295147905179352830000"),
    (0x44B52D02C7E14AF5, "9.999999999999997e+22"),
    (0x44B52D02C7E14AF6, "1e+23"),
    (0x44B52D02C7E14AF7, "1.0000000000000001e+23"),
    (0x444B1AE4D6E2EF4E, "999999999999999700000"),
    (0x444B1AE4D6E2EF4F, "999999999999999900000"),
    (0x444B1AE4D6E2EF50, "1e+21"),
    (0x3EB0C6F7A0B5ED8D, "0.000001"),
    (0x41B3DE4355555553, "333333333.3333332"),
    (0x41B3DE4355555554, "333333333.33333325"),
    (0x41B3DE4355555555, "333333333.3333333"),
    (0x41B3DE4355555556, "333333333.3333334"),
    (0x41B3DE4355555557, "333333333.33333343"),
    (0xBECBF647612F3696, "-0.0000033333333333333333"),
    (0x43143FF3C1CB0959, "1424953923781206.2"),
]


def test_rfc8785_number_vectors() -> None:
    values = [struct.unpack(">d", bits.to_bytes(8, "big"))[0] for bits, _ in RFC_VECTORS]
    pairs = _canonical_pairs(values)
    expected = [text for _, text in RFC_VECTORS]
    assert [want for want, _ in pairs] == expected, "Python 侧 RFC 向量已漂移"
    assert [got for _, got in pairs] == expected, "Java 侧 RFC 向量不一致"
    _assert_all_equal(pairs, "RFC 8785 向量")


# ---------------------------------------------------------------------------
# 2. 随机双精度
# ---------------------------------------------------------------------------


def _random_finite_doubles(count: int, seed: int = 20261212) -> list[float]:
    rng = random.Random(seed)
    values: list[float] = []
    while len(values) < count:
        bits = rng.getrandbits(64)
        value = struct.unpack(">d", bits.to_bytes(8, "big"))[0]
        if value != value or value in (float("inf"), float("-inf")):
            continue
        values.append(value)
    # 补几个边界值，随机位模式不一定覆盖
    values.extend([0.0, -0.0, 5e-324, 1.7976931348623157e308, 1e21, 1e-7, 2**53 * 1.0])
    return values


def test_ten_thousand_random_doubles_zero_diff() -> None:
    values = _random_finite_doubles(10_000)
    pairs = _canonical_pairs(values)
    _assert_all_equal(pairs, "随机双精度")


# ---------------------------------------------------------------------------
# 3. 嵌套结构 / 字符串转义
# ---------------------------------------------------------------------------

_UNICODE_POOL = [
    "a", "Z", "0", " ", '"', "\\", "\n", "\t", "\x00", "\x1f",
    "é", "€", "中", "😀", "\u007f", "\u00a0", "\u2028",
]


def _random_structure(rng: random.Random, depth: int = 0) -> Any:
    roll = rng.random()
    if depth > 4 or roll < 0.35:
        kind = rng.choice(["string", "number", "bool", "null"])
        if kind == "string":
            return "".join(rng.choice(_UNICODE_POOL) for _ in range(rng.randint(0, 6)))
        if kind == "number":
            return rng.choice(
                [0, -0.0, 1, -1, 1e-7, 1e21, rng.uniform(-1e6, 1e6), rng.randint(-2**40, 2**40)]
            )
        if kind == "bool":
            return rng.choice([True, False])
        return None
    if roll < 0.7:
        return [_random_structure(rng, depth + 1) for _ in range(rng.randint(0, 4))]
    keys: set[str] = set()
    while len(keys) < rng.randint(0, 5):
        keys.add("".join(rng.choice(_UNICODE_POOL[:8]) for _ in range(rng.randint(1, 4))))
    return {key: _random_structure(rng, depth + 1) for key in keys}


def test_three_thousand_nested_structures_zero_diff() -> None:
    rng = random.Random(8785)
    values = [_random_structure(rng) for _ in range(3_000)]
    pairs = _canonical_pairs(values)
    _assert_all_equal(pairs, "嵌套结构")


def test_string_escape_edges() -> None:
    values = [
        "a\x00b",
        "\x01\x02\x1f",
        'quote"backslash\\slash/',
        "\b\f\n\r\t",
        "中文€é",
        "😀\u200d👨‍👩‍👧",
        "",
    ]
    pairs = _canonical_pairs(values)
    _assert_all_equal(pairs, "字符串转义")


def test_object_key_order_is_utf16() -> None:
    values = [
        {"€": 1, "\n": 2},
        {"é": 1, "e": 2},
        {"\uE000": 2, "\U0001F600": 1},
        {"b": 1, "a": 2, "B": 3, "A": 4},
    ]
    pairs = _canonical_pairs(values)
    _assert_all_equal(pairs, "键排序")


# ---------------------------------------------------------------------------
# 4. payloadHash 与 golden 样本
# ---------------------------------------------------------------------------


def _golden_examples() -> list[dict[str, Any]]:
    files = sorted(EXAMPLES.glob("*.json"))
    assert files, "未找到 golden 样本"
    return [json.loads(path.read_text(encoding="utf-8")) for path in files]


def test_payload_hash_matches_all_golden_examples() -> None:
    events = _golden_examples()
    results = _run_java("hash", events)
    for event, result in zip(events, results):
        want = jcs.payload_hash(event)
        assert result.get("hash") == want, (
            f"{event.get('eventId')}: python={want} java={result.get('hash')}"
        )


# ---------------------------------------------------------------------------
# 5. 负向样本：判定与规则码
# ---------------------------------------------------------------------------


def _base_event() -> dict[str, Any]:
    event = _golden_examples()[0]
    # 统一用同一个来源，避免样本顺序变化导致断言失效
    event = dict(event)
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


def _mutate(**changes: Any) -> dict[str, Any]:
    event = _base_event()
    for key, value in changes.items():
        if value is _DROP:
            event.pop(key, None)
        else:
            event[key] = value
    if "payloadHash" not in changes:
        event["payloadHash"] = jcs.payload_hash(event)
    return event


_DROP = object()


NEGATIVE_CASES: list[tuple[str, dict[str, Any], list[str]]] = [
    ("e001_event_id_format", _mutate(eventId="no-colons"), ["E001"]),
    ("e002_prefix_mismatch", _mutate(eventId="GPS_PLATFORM:GantryCapture:SAMPLE-0001"), ["E002"]),
    ("e003_type_mismatch", _mutate(eventId="IOTDA:StationCapture:SAMPLE-0001"), ["E003"]),
    ("e004_payload_type", _mutate(payload="not-an-object"), ["E004", "E005"]),
    ("e005_missing_pk", _mutate(payload={"other": "x"}), ["E005"]),
    ("e006_source_key", _mutate(sourceKey="WRONG"), ["E006"]),
    ("e007_operation", _mutate(operation="UPSERT"), ["E007"]),
    # DELETE 不参与主键推导，因此这里只有"能力不支持 + payload 非空"，没有 E006
    ("e008_delete_payload", _mutate(operation="DELETE", payload={"big_id": "x"}), ["E007", "E008"]),
    ("v001_unknown_quality", _mutate(versionQuality="ORDERED"), ["V001"]),
    ("v002_ordered_quality", _mutate(sourceVersion="v1", versionQuality="SOURCE_VERSION_UNKNOWN"), ["V002"]),
    ("t001_unknown_tz", _mutate(sourceTimeZone="Mars/Olympus"), ["T001"]),
    ("t002_bad_event_time", _mutate(eventTime="not-a-time"), ["T002"]),
    ("t003_bad_ingest_time", _mutate(ingestTime="2026-12-11"), ["T003"]),
    ("t004_clock_skew", _mutate(eventTime="2026-12-11T10:30:00+08:00", ingestTime="2026-12-11T10:20:00+08:00"), ["T004"]),
    ("t006_business_date", _mutate(businessDate="2020-01-01"), ["T006"]),
    ("h002_hash_mismatch", _mutate(payloadHash="sha256:deadbeef"), ["H002"]),
]


def _python_judgement(event: dict[str, Any]) -> tuple[bool, list[str]]:
    issues = validate_events.Validator(strict_hash=True).validate(event, 1)
    errors = [issue for issue in issues if issue.level == "error" and issue.code[0] in ENVELOPE_PREFIXES]
    return (not errors, sorted({issue.code for issue in errors}))


def test_sixteen_negative_cases_match_codes() -> None:
    events = [case[1] for case in NEGATIVE_CASES]
    results = _run_java("validate", events, registry=REGISTRY)

    for (name, event, expected), result in zip(NEGATIVE_CASES, results):
        py_ok, py_codes = _python_judgement(event)
        java_ok = result.get("ok")
        java_codes = sorted(result.get("codes", []))
        assert py_ok is False, f"{name}: Python 应拒收"
        assert py_codes == expected, f"{name}: Python 码 {py_codes} 与期望 {expected} 不符"
        assert java_ok is False, f"{name}: Java 应拒收，实际 {result}"
        assert java_codes == py_codes, f"{name}: Java 码 {java_codes} 与 Python 码 {py_codes} 不符"


def test_golden_events_pass_on_both_sides() -> None:
    events = _golden_examples()
    results = _run_java("validate", events, registry=REGISTRY)
    for event, result in zip(events, results):
        py_ok, py_codes = _python_judgement(event)
        assert py_ok, f"{event.get('eventId')}: Python 拒收 {py_codes}"
        assert result.get("ok") is True, f"{event.get('eventId')}: Java 拒收 {result}"
        assert result.get("codes") == [], f"{event.get('eventId')}: Java 报了错码 {result}"


def test_legal_delete_passes_on_both_sides(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """合法 DELETE 不能被主键规则误杀（跨语言）。

    现网注册表里没有来源支持 DELETE，这条语义只被负向用例间接覆盖：把主键推导改回
    "无条件执行"，负向用例只是多报一个 E006，看起来仍然"两侧一致"，而真正的合法
    DELETE 会被 E005 直接拒收——这正是修复前 Java/Python 各自的真实缺陷。

    这里临时给 GantryCapture 放开 DELETE 能力，喂一条空 payload 的 DELETE：
    两侧都不应出现 E005/E006/E008。S* 不参与断言（schema 是构建期按旧能力生成的
    静态文件，且 Java 运行时按设计不做 JSON Schema 校验）。
    """

    registry = json.loads(REGISTRY.read_text(encoding="utf-8"))
    for source in registry["sources"]:
        if source["sourceSystem"] == "HUAWEI_IOTDA" and source["sourceEventType"] == "GantryCapture":
            source["operations"]["supported"] = ["INSERT", "UPDATE", "DELETE"]
    registry_path = tmp_path / "registry-with-delete.json"
    registry_path.write_text(json.dumps(registry, ensure_ascii=False), encoding="utf-8")
    monkeypatch.setattr(validate_events, "REGISTRY", registry_path)

    event = _mutate(operation="DELETE", payload={})
    _py_ok, py_codes = _python_judgement(event)
    assert py_codes == [], f"合法 DELETE 被信封规则误杀：{py_codes}"

    result = _run_java("validate", [event], registry=registry_path)[0]
    assert result.get("codes") == [], f"Java 侧误杀合法 DELETE：{result}"
    assert result.get("ok") is True, result


# ---------------------------------------------------------------------------
# 6. 负向元测试：证明门禁本身会红
# ---------------------------------------------------------------------------


def test_comparator_detects_mismatch() -> None:
    """如果比较器永远返回相等，上面所有对拍都没有意义。"""

    with pytest.raises(AssertionError):
        _assert_all_equal([("1e+23", "1.0E23")], "人为制造的不一致")


def test_wrong_formatter_would_be_caught() -> None:
    """模拟"直接用 Java Double.toString"的退化实现，必须被 RFC 向量抓到。"""

    values = [1e23, 1e21, 1e-7]
    pairs = [(jcs.canonicalize(value), str(value)) for value in values]
    with pytest.raises(AssertionError):
        _assert_all_equal(pairs, "退化实现")


def test_java_bytecode_is_java21() -> None:
    _ensure_java_built()
    class_file = CONTRACT_CLASSES / "com" / "ruoyi" / "contract" / "ContractModule.class"
    assert class_file.exists(), "缺少 ContractModule.class"
    data = class_file.read_bytes()
    major = int.from_bytes(data[6:8], "big")
    assert major == 65, f"必须是 Java 21 字节码（major 65，ADR-062 修订），实际 {major}"


def test_registry_is_loaded_with_all_sources() -> None:
    """Java 侧必须真的读到了注册表；读到 0 条会让 S003 把所有事件判死。"""

    events = _golden_examples()
    results = _run_java("validate", events, registry=REGISTRY)
    for result in results:
        assert "S003" not in result.get("codes", []), f"注册表未加载: {result}"


def test_cli_survives_one_bad_line() -> None:
    """一条坏样本不能让整批对拍失效。

    NDJSON 批处理里只要有一条语法错误，如果进程直接退出，剩下的 9999 条样本
    就白跑了；更糟的是测试会误以为"Java 侧没有差异"。这里断言坏行被单独标记、
    后续行仍然正常输出。
    """

    _ensure_java_built()
    command = ["java", "-cp", str(CONTRACT_CLASSES), MAIN_CLASS, "canon"]
    completed = subprocess.run(
        command,
        input='{"a":1}\n{broken\n{"b":2}\n',
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert completed.returncode == 0, completed.stderr
    lines = [line for line in completed.stdout.split("\n") if line.strip()]
    assert len(lines) == 3, lines
    assert json.loads(lines[0])["canonical"] == '{"a":1}'
    assert "error" in json.loads(lines[1]), "坏行必须单独报错"
    assert json.loads(lines[2])["canonical"] == '{"b":2}', "坏行之后的输入必须继续处理"
