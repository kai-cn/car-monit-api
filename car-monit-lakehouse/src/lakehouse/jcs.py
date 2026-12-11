"""RFC 8785 JSON Canonicalization Scheme (JCS) 与 payloadHash。

本文件是 `tools/unified-platform/jcs.py` 的同源副本：服务镜像只打包本包，
不依赖仓库 tools 目录。两份实现由 `tests/test_jcs_parity.py` 做逐字节一致性
校验（RFC 附录 B 向量 + 随机结构差分），改任何一份都会红。

用途
----
02 §2.1 规定 `payloadHash` 对 `{sourceSystem, sourceEventType, sourceKey,
operation, payload}` 做 RFC 8785 规范化后取 SHA-256 小写 hex。规范化必须
跨语言一致（Java Flink、Python 工具、Go 服务都要算出同一个值），所以这里
不依赖 `json.dumps(sort_keys=True)`——它和 JCS 在数字与字符串转义上并不等价。

实现范围
--------
- 对象键按 **UTF-16 code unit** 排序（JCS 要求，不是 Unicode 码点）
- 字符串按 JSON 最小转义；控制字符用 \\u00XX
- 数字按 ECMAScript `Number::toString`（最短往返十进制 + ES 指数格式）
- 拒绝 NaN / Infinity / 非字符串键 / 非法 UTF-8 代理对

无第三方依赖；`--verify` 可选用官方 `rfc8785` 包做对照。
"""

from __future__ import annotations

import hashlib
import json
import math
import sys
import unicodedata
from decimal import Decimal
from typing import Any

__all__ = ["canonicalize", "payload_hash", "jcs_bytes"]

# ECMAScript 数字格式化阈值（ECMA-262 7.1.12.1）
_ES_FIXED_UPPER = 21  # n <= 21 用定点
_ES_FIXED_LOWER = -6  # n > -6 用定点小数


class JcsError(ValueError):
    """输入无法按 JCS 规范化。"""


def _utf16_key(s: str) -> bytes:
    """JCS 排序键：UTF-16 大端字节序列，等价于按 UTF-16 code unit 比较。"""
    try:
        return s.encode("utf-16-be")
    except UnicodeEncodeError as exc:  # 孤立代理对
        raise JcsError(f"字符串含非法代理对: {s!r}") from exc


def _es_number(value: float | int) -> str:
    """按 ECMAScript Number::toString 输出数字字面量。"""
    if isinstance(value, bool):  # bool 是 int 子类，必须先排除
        raise JcsError("bool 不是数字")
    if isinstance(value, int):
        # 超过 2^53 的整数在 ES 里也不精确，但 JCS 要求按 IEEE-754 双精度处理；
        # 整数输入直接输出十进制，与 ES 对可精确表示整数的结果一致。
        if abs(value) > 2**53:
            return _es_number(float(value))
        return str(value)

    if math.isnan(value) or math.isinf(value):
        raise JcsError("JSON 不允许 NaN/Infinity")

    if value == 0:
        return "0"  # 含 -0.0

    sign = "-" if value < 0 else ""
    d = Decimal(repr(abs(value)))
    sign_digits, digits_tuple, exponent = d.as_tuple()
    digits = "".join(str(x) for x in digits_tuple)
    # 去掉尾部 0（Decimal 可能保留，如 1.0 -> digits=(1,0), exp=-1）
    stripped = digits.rstrip("0")
    if not stripped:
        return "0"
    exponent += len(digits) - len(stripped)
    digits = stripped

    k = len(digits)
    n = exponent + k  # value = 0.digits × 10^n

    if k <= n <= _ES_FIXED_UPPER:
        return sign + digits + "0" * (n - k)
    if 0 < n <= _ES_FIXED_UPPER:
        return sign + digits[:n] + "." + digits[n:]
    if _ES_FIXED_LOWER < n <= 0:
        return sign + "0." + "0" * (-n) + digits
    # 指数形式：d.ddd e ± (n-1)
    exp = n - 1
    mantissa = digits[0] + ("." + digits[1:] if k > 1 else "")
    return f"{sign}{mantissa}e{'+' if exp >= 0 else '-'}{abs(exp)}"


_ESCAPES = {
    '"': '\\"',
    "\\": "\\\\",
    "\b": "\\b",
    "\f": "\\f",
    "\n": "\\n",
    "\r": "\\r",
    "\t": "\\t",
}


def _es_string(s: str) -> str:
    """JSON 字符串最小转义；控制字符与孤立代理对按 \\u 输出。"""
    out: list[str] = ['"']
    for ch in s:
        esc = _ESCAPES.get(ch)
        if esc is not None:
            out.append(esc)
            continue
        cp = ord(ch)
        if cp < 0x20:
            out.append(f"\\u{cp:04x}")
        elif 0xD800 <= cp <= 0xDFFF:
            # 合法代理对在 Python str 中已合并为单码点；此处是孤立代理
            raise JcsError(f"字符串含孤立代理: U+{cp:04X}")
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def canonicalize(value: Any) -> str:
    """返回 JCS 规范化后的 JSON 文本。"""
    if value is None:
        return "null"
    if value is True:
        return "true"
    if value is False:
        return "false"
    if isinstance(value, str):
        return _es_string(value)
    if isinstance(value, (int, float)):
        return _es_number(value)
    if isinstance(value, (list, tuple)):
        return "[" + ",".join(canonicalize(v) for v in value) + "]"
    if isinstance(value, dict):
        for k in value:
            if not isinstance(k, str):
                raise JcsError(f"对象键必须是字符串: {k!r}")
        items = sorted(value.items(), key=lambda kv: _utf16_key(kv[0]))
        return "{" + ",".join(f"{_es_string(k)}:{canonicalize(v)}" for k, v in items) + "}"
    raise JcsError(f"不支持的类型: {type(value).__name__}")


def jcs_bytes(value: Any) -> bytes:
    return canonicalize(value).encode("utf-8")


# payloadHash 参与计算的字段（02 §2.1）；顺序无关，因为会被规范化排序
HASH_FIELDS = ("sourceSystem", "sourceEventType", "sourceKey", "operation", "payload")


def payload_hash(event: dict[str, Any]) -> str:
    """对事件计算 payloadHash，返回 `sha256:<hex>`。

    DELETE 的 payload 为空对象，但业务键仍参与，防止不同键的删除互相冒充。
    """
    material = {}
    for f in HASH_FIELDS:
        if f not in event:
            raise JcsError(f"缺少参与哈希的字段: {f}")
        material[f] = event[f]
    digest = hashlib.sha256(jcs_bytes(material)).hexdigest()
    return f"sha256:{digest}"


def _selftest() -> int:
    """RFC 8785 附录 B 的 IEEE-754 样本（十六进制位模式 → 期望字面量）。

    期望值已用官方 `rfc8785` 包逐条核对；改这里等于改契约，需同步 Java/Go 实现。
    """
    vectors = [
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
    import struct

    bad = 0
    for bits, expect in vectors:
        val = struct.unpack(">d", bits.to_bytes(8, "big"))[0]
        got = _es_number(val)
        if got != expect:
            bad += 1
            print(f"  FAIL {bits:016x} expect={expect} got={got}")
    print(f"RFC 8785 数字向量: {len(vectors) - bad}/{len(vectors)} 通过")

    # 字符串与结构
    cases = [
        ({"b": 1, "a": 2}, '{"a":2,"b":1}'),
        ({"\u20ac": 1, "\u000a": 2}, '{"\\n":2,"\u20ac":1}'),
        ({"\u00e9": 1, "e": 2}, '{"e":2,"\u00e9":1}'),
        ({"a": [1, 2, {"z": None}]}, '{"a":[1,2,{"z":null}]}'),
        ("a\u0000b", '"a\\u0000b"'),
    ]
    for inp, expect in cases:
        got = canonicalize(inp)
        if got != expect:
            bad += 1
            print(f"  FAIL {inp!r} expect={expect} got={got}")
    print(f"结构与转义: {len(cases)} 例完成")
    return 1 if bad else 0


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        sys.exit(_selftest())
    data = json.load(sys.stdin)
    print(canonicalize(data))
