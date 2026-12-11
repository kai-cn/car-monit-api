"""版本收敛：同一 `event_id` 的多次投递，只保留版本序最高的一行。

三条不变量（`tests/test_silver_versioning.py` 逐条断言）
-----------------------------------------------------
1. 一个 `event_id` 在 Silver 里**只有一行**，且 `is_current=true`。历史版本留在
   Bronze（append-only、可按 `raw_ref` 回查），Silver 只放"当前状态"——02 §3.4
   的"保留最高版本"就是这个意思。若 Silver 也留全部版本，Gold 每算一个指标都
   要先做一次去重，5 万条/s 下这一步比写入还贵。
2. **有序版本按数值比较**：`sourceVersion` 多数来源是自增 LSN/序列号，字符串比较
   会把 `"10"` 排在 `"9"` 前面，导致回退到旧版本。数字串一律按整数比。
3. **无序版本不猜**：来源不给版本号时（`SOURCE_VERSION_UNKNOWN`），不能声称
   "后到的就是最新"——Kafka 分区重放、跨天补数都会打乱到达顺序。此时用
   **内容摘要的字典序最大值**做确定性收敛：同一批输入永远收敛到同一行（重跑幂等），
   并在 `quality_flags` 打 `SOURCE_VERSION_UNKNOWN` 留痕，让 Gold 与人工知道
   "这行的版本序不可信"。

`VERSION_CONFLICT`：同一 `event_id` 的两次投递**版本号相同但内容不同**。这是来源方
版本管理的 bug（同一版本号对应两份内容），不能静默覆盖，也不能随机挑一个——
按内容摘要取最大者，并打标留痕。
"""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from typing import Any, Iterable, Mapping

from . import common as C

#: 操作优先级：同一版本号下 DELETE 必须赢，否则"删了又冒出来"。
_OPERATION_RANK: dict[str, int] = {
    "DELETE": 5,
    "REPAIR": 4,
    "SNAPSHOT": 3,
    "UPDATE": 2,
    "INSERT": 1,
}

#: 内容摘要**排除**的列：这些是"投递痕迹"或"派生结果"，不构成业务内容差异。
#: 不排除的话，同一条事件被重复投递两次（`raw_ref`/`ingest_time` 不同）会被
#: 误判成 `VERSION_CONFLICT`，把正常去重变成告警风暴。
_CONTENT_EXCLUDED: frozenset[str] = frozenset(
    {
        "raw_ref",
        "ingest_time",
        "is_current",
        "quality_flags",
        "dimension_version",
        "load_date",
        "algorithm_version",
        "schema_version",
    }
)

#: 决策留痕最多保留多少条（一天的冲突一般是个位数，上限只是防内存）。
MAX_DECISIONS = 200


@dataclass(frozen=True)
class ConvergeResult:
    """收敛结果。`superseded` 是"被更高版本顶掉"的行数（不是事件数）。"""

    rows: list[dict[str, Any]] = field(default_factory=list)
    superseded: int = 0
    conflicts: int = 0
    unknown_version: int = 0
    decisions: tuple[dict[str, Any], ...] = ()

    @property
    def kept(self) -> int:
        return len(self.rows)

    def as_dict(self) -> dict[str, Any]:
        return {
            "kept": self.kept,
            "superseded": self.superseded,
            "conflicts": self.conflicts,
            "unknownVersion": self.unknown_version,
        }


def _version_key(value: Any) -> tuple[int, int, str]:
    """版本序键：无版本 < 数字版本（按数值）< 非数字版本（按字典序）。

    三类不能混：把 `None` 当成 `0` 会让"无版本"排到"版本 1"之前；把数字串按
    字符串比会让 `"10" < "9"`。
    """

    if value is None:
        return (0, 0, "")
    text = str(value).strip()
    if not text:
        return (0, 0, "")
    try:
        return (1, int(text), "")
    except ValueError:
        return (2, 0, text)


def _content_digest(row: Mapping[str, Any]) -> str:
    """业务内容的确定性摘要（用于无版本时的收敛与冲突判定）。"""

    payload = {
        key: value for key, value in row.items() if key not in _CONTENT_EXCLUDED
    }
    blob = json.dumps(payload, ensure_ascii=False, sort_keys=True, default=str)
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()


def _rank(row: Mapping[str, Any]) -> tuple[Any, ...]:
    """收敛排序键：版本 → 操作 → 内容摘要。**最后一位保证全序**，不依赖输入顺序。"""

    operation = str(row.get("operation") or "").upper()
    return (
        _version_key(row.get("source_version")),
        _OPERATION_RANK.get(operation, 0),
        _content_digest(row),
    )


def _with_flag(row: Mapping[str, Any], flag: str) -> dict[str, Any]:
    """返回带额外标记的副本；标记列表保持有序去重（重跑幂等的前提）。"""

    merged = set(row.get("quality_flags") or ())
    merged.add(flag)
    out = dict(row)
    out["quality_flags"] = sorted(merged)
    return out


def converge(
    rows: Iterable[Mapping[str, Any]],
    *,
    key: str = "event_id",
) -> ConvergeResult:
    """按 `key` 收敛到一个版本；输入顺序不影响输出（这是幂等的基础）。

    `rows` 应当是**同一张表**的行（pipeline 按表分组后调用）。混表调用不会报错，
    但事件 ID 相同时会跨表收敛——那是调用方的错，测试里有一条负向用例盯着。
    """

    groups: dict[str, list[dict[str, Any]]] = {}
    for raw in rows:
        row = dict(raw)
        identifier = str(row.get(key) or "")
        if not identifier:
            # 没有主键的行无法收敛，也不能悄悄丢：交给调用方去拒收
            raise C.SilverError("DQ-001", f"收敛时发现 {key} 为空的行")
        groups.setdefault(identifier, []).append(row)

    kept: list[dict[str, Any]] = []
    superseded = 0
    conflicts = 0
    unknown = 0
    decisions: list[dict[str, Any]] = []

    for identifier in sorted(groups):
        candidates = groups[identifier]
        top = max(candidates, key=_rank)
        winner = top
        winner_key = _version_key(winner.get("source_version"))

        if len(candidates) > 1:
            superseded += len(candidates) - 1
            same_version = [
                row
                for row in candidates
                if _version_key(row.get("source_version")) == winner_key
            ]
            digests = {_content_digest(row) for row in same_version}
            if len(digests) > 1:
                conflicts += 1
                winner = _with_flag(winner, C.VERSION_CONFLICT)
            if len(decisions) < MAX_DECISIONS:
                decisions.append(
                    {
                        "key": identifier,
                        "candidates": len(candidates),
                        "winnerVersion": winner.get("source_version"),
                        "winnerRawRef": winner.get("raw_ref"),
                        "loserRawRefs": [
                            row.get("raw_ref") for row in candidates if row is not top
                        ],
                        "rule": (
                            "VERSION_CONFLICT"
                            if len(digests) > 1
                            else "HIGHEST_SOURCE_VERSION"
                        ),
                    }
                )

        if winner_key[0] == 0:
            # 无版本：明确标记"顺序不可信"，而不是假装它是最新
            unknown += 1
            winner = _with_flag(winner, C.SOURCE_VERSION_UNKNOWN)
            if len(candidates) > 1 and len(decisions) < MAX_DECISIONS:
                decisions.append(
                    {
                        "key": identifier,
                        "candidates": len(candidates),
                        "winnerVersion": None,
                        "winnerRawRef": winner.get("raw_ref"),
                        "rule": "CONTENT_DIGEST_DETERMINISTIC",
                    }
                )

        winner["is_current"] = True
        kept.append(winner)

    return ConvergeResult(
        rows=kept,
        superseded=superseded,
        conflicts=conflicts,
        unknown_version=unknown,
        decisions=tuple(decisions),
    )


def merge(
    existing: Iterable[Mapping[str, Any]],
    incoming: Iterable[Mapping[str, Any]],
    *,
    key: str = "event_id",
) -> ConvergeResult:
    """把"表里已有的行"与"本批新算出的行"一起收敛。

    这是**迟到/乱序数据的唯一正确处理方式**：不能拿新行直接覆盖旧行（迟到的是
    低版本，覆盖会把新版本冲掉），也不能只比本批内部（跨批次的版本序会丢）。
    必须并起来看，再选出唯一的赢家。
    """

    return converge([*existing, *incoming], key=key)


__all__ = [
    "ConvergeResult",
    "MAX_DECISIONS",
    "converge",
    "merge",
]
