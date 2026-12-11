"""JCS 副本与 tools/unified-platform/jcs.py 必须逐字节一致。

服务镜像不带仓库 tools 目录，所以复制了一份实现。复制就会漂移，因此这里做
差分校验：只要两份实现算出的规范化字节不同，测试立刻失败。
"""

from __future__ import annotations

import importlib.util
import json
import random
import string
import struct
from pathlib import Path

import pytest

from lakehouse import jcs as service_jcs

REPO_ROOT = Path(__file__).resolve().parents[2]
TOOL_PATH = REPO_ROOT / "tools/unified-platform/jcs.py"


def load_tool_jcs():
    spec = importlib.util.spec_from_file_location("tool_jcs", TOOL_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


@pytest.fixture(scope="module")
def tool_jcs():
    if not TOOL_PATH.exists():  # pragma: no cover - 单独分发服务时跳过
        pytest.skip("tools/unified-platform/jcs.py 不存在")
    return load_tool_jcs()


class TestParity:
    def test_rfc_vectors(self, tool_jcs) -> None:
        vectors = [
            0.0, -0.0, 1.0, 1.7976931348623157e308, 9007199254740992.0,
            295147905179352830000.0, 9.999999999999997e22, 1e23,
            0.000001, 0.0000009999999999999999, 333333333.3333332,
            -0.0000033333333333333333, 1424953923781206.2,
        ]
        for value in vectors:
            assert service_jcs.canonicalize(value) == tool_jcs.canonicalize(value)

    def test_random_doubles(self, tool_jcs) -> None:
        random.seed(20261211)
        checked = 0
        for _ in range(3000):
            bits = random.getrandbits(64)
            value = struct.unpack(">d", bits.to_bytes(8, "big"))[0]
            if value != value or value in (float("inf"), float("-inf")):
                continue
            checked += 1
            assert service_jcs.canonicalize(value) == tool_jcs.canonicalize(value)
        assert checked > 2900

    def test_random_structures(self, tool_jcs) -> None:
        random.seed(7)

        def build(depth: int = 0):
            roll = random.random()
            if depth > 3 or roll < 0.25:
                return random.choice(
                    [
                        None,
                        True,
                        False,
                        random.randint(-10**9, 10**9),
                        random.uniform(-1e6, 1e6),
                        "".join(random.choices(string.printable, k=6)),
                        "中文键值",
                    ]
                )
            if roll < 0.5:
                return [build(depth + 1) for _ in range(random.randint(0, 4))]
            return {
                "".join(random.choices(string.ascii_letters + string.digits, k=random.randint(1, 6))): build(depth + 1)
                for _ in range(random.randint(0, 5))
            }

        for _ in range(500):
            value = build()
            assert service_jcs.canonicalize(value) == tool_jcs.canonicalize(value)

    def test_payload_hash_same(self, tool_jcs) -> None:
        event = {
            "sourceSystem": "HUAWEI_IOTDA",
            "sourceEventType": "GantryCapture",
            "sourceKey": "7f3c1a9e",
            "operation": "INSERT",
            "payload": {"snapshottime": "2026-12-11 10:20:30", "platenumber": "赣B21E85"},
        }
        assert service_jcs.payload_hash(event) == tool_jcs.payload_hash(event)

    def test_delete_payload_hash_same(self, tool_jcs) -> None:
        event = {
            "sourceSystem": "ETC_CENTER",
            "sourceEventType": "TollSettlement",
            "sourceKey": "k1",
            "operation": "DELETE",
            "payload": {},
        }
        assert service_jcs.payload_hash(event) == tool_jcs.payload_hash(event)


def test_utf16_key_order_differs_from_codepoint() -> None:
    """JCS 按 UTF-16 code unit 排序；星形平面字符会排在 BMP 字符之前。"""

    data = {"\U0001F600": 1, "\uFFFF": 2}
    canonical = service_jcs.canonicalize(data)
    # UTF-16 下 U+1F600 = D83D DE00，D83D < FFFF，所以 emoji 在前
    assert canonical.index("\U0001F600") < canonical.index("\uFFFF")
    assert json.loads(canonical) == data
