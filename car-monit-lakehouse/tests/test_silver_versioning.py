"""版本收敛：一个 `event_id` 一行、版本序按数值比、无序版本不猜。

这三条一旦错，症状都是"数少了但没人报错"：
- 留了多行 → Gold 每个指标都要先去重，不去重就把同一条事件算两次；
- `"10" < "9"` → 迟到的高版本被低版本顶掉，静默回退；
- 无版本时按到达顺序 → Kafka 重放/跨天补数后结果不稳定，重跑不幂等。
"""

from __future__ import annotations

import pytest

from lakehouse.silver import common as C
from lakehouse.silver.versioning import MAX_DECISIONS, converge, merge

from .test_silver_support import at


def row(event_id: str = "e1", version: str | None = "1", **over) -> dict:
    base = {
        "event_id": event_id,
        "source_version": version,
        "operation": "INSERT",
        "event_time": at(0),
        "business_date": "2026-12-11",
        "plate_key": "p1",
        "raw_ref": f"bronze://t/0/{event_id}-{version}",
        "is_current": True,
        "quality_flags": [],
    }
    base.update(over)
    return base


class TestSingleRowPerKey:
    def test_duplicate_delivery_collapses_to_one_row(self) -> None:
        result = converge([row(version="1"), row(version="2")])
        assert result.kept == 1
        assert result.rows[0]["source_version"] == "2"
        assert result.superseded == 1

    def test_winner_is_marked_current(self) -> None:
        result = converge([row(version="1"), row(version="2")])
        assert result.rows[0]["is_current"] is True

    def test_distinct_keys_are_kept_separately(self) -> None:
        result = converge([row("e1"), row("e2")])
        assert {r["event_id"] for r in result.rows} == {"e1", "e2"}

    def test_empty_key_raises_instead_of_dropping(self) -> None:
        with pytest.raises(C.SilverError) as exc:
            converge([row(event_id="")])
        assert exc.value.code == "DQ-001"


class TestVersionOrdering:
    def test_numeric_versions_compare_numerically(self) -> None:
        """`"10"` 必须大于 `"9"`：字符串比较会让高版本被低版本顶掉。"""

        result = converge([row(version="9"), row(version="10")])
        assert result.rows[0]["source_version"] == "10"

    def test_missing_version_sorts_below_any_version(self) -> None:
        result = converge([row(version=None), row(version="0")])
        assert result.rows[0]["source_version"] == "0"

    def test_non_numeric_version_uses_lexicographic_order(self) -> None:
        result = converge([row(version="abc"), row(version="abd")])
        assert result.rows[0]["source_version"] == "abd"

    def test_input_order_does_not_matter(self) -> None:
        rows = [row(version="1"), row(version="3"), row(version="2")]
        forward = converge(rows)
        backward = converge(list(reversed(rows)))
        assert forward.rows == backward.rows


class TestOperationRanking:
    def test_delete_wins_at_same_version(self) -> None:
        """同一版本号下 DELETE 必须赢，否则"删了又冒出来"。"""

        result = converge(
            [
                row(version="5", operation="INSERT"),
                row(version="5", operation="DELETE", is_deleted=True),
            ]
        )
        assert result.rows[0]["operation"] == "DELETE"

    def test_repair_beats_update(self) -> None:
        result = converge(
            [row(version="5", operation="UPDATE"), row(version="5", operation="REPAIR")]
        )
        assert result.rows[0]["operation"] == "REPAIR"


class TestConflicts:
    def test_same_version_different_content_is_flagged(self) -> None:
        """同一版本号两份内容：来源方版本管理有 bug，不能静默覆盖。"""

        result = converge([row(version="3", plate_key="p1"), row(version="3", plate_key="p2")])
        assert result.conflicts == 1
        assert C.VERSION_CONFLICT in result.rows[0]["quality_flags"]

    def test_same_version_same_content_is_not_a_conflict(self) -> None:
        result = converge([row(version="3"), row(version="3", raw_ref="bronze://t/0/other")])
        assert result.conflicts == 0

    def test_delivery_traces_do_not_count_as_content(self) -> None:
        """`raw_ref` / `ingest_time` 是投递痕迹：不同不是"内容不同"。"""

        result = converge(
            [
                row(version="3", raw_ref="a", ingest_time=at(1)),
                row(version="3", raw_ref="b", ingest_time=at(2)),
            ]
        )
        assert result.conflicts == 0

    def test_conflict_winner_is_deterministic(self) -> None:
        a = row(version="3", plate_key="p1")
        b = row(version="3", plate_key="p2")
        assert converge([a, b]).rows == converge([b, a]).rows


class TestUnknownVersion:
    def test_unknown_version_is_flagged(self) -> None:
        result = converge([row(version=None)])
        assert result.unknown_version == 1
        assert C.SOURCE_VERSION_UNKNOWN in result.rows[0]["quality_flags"]

    def test_unknown_version_uses_content_digest_not_arrival(self) -> None:
        a = row(version=None, plate_key="p1")
        b = row(version=None, plate_key="p2")
        first = converge([a, b])
        second = converge([b, a])
        assert first.rows == second.rows

    def test_unknown_version_flags_are_sorted(self) -> None:
        result = converge([row(version=None, quality_flags=["LATE"])])
        assert result.rows[0]["quality_flags"] == sorted(result.rows[0]["quality_flags"])


class TestMergeWithExisting:
    def test_late_lower_version_does_not_overwrite(self) -> None:
        """迟到的是低版本：直接覆盖会把新版本冲掉。"""

        existing = [row(version="5", plate_key="new")]
        incoming = [row(version="4", plate_key="old")]
        result = merge(existing, incoming)
        assert result.rows[0]["plate_key"] == "new"
        assert result.superseded == 1

    def test_late_higher_version_wins(self) -> None:
        existing = [row(version="5", plate_key="old")]
        incoming = [row(version="6", plate_key="new")]
        assert merge(existing, incoming).rows[0]["plate_key"] == "new"

    def test_merge_is_idempotent(self) -> None:
        existing = [row(version="5")]
        incoming = [row(version="5")]
        once = merge(existing, incoming)
        twice = merge(once.rows, incoming)
        assert once.rows == twice.rows


class TestDecisionTrail:
    def test_decisions_record_the_rule(self) -> None:
        result = converge([row(version="1"), row(version="2")])
        assert result.decisions[0]["rule"] == "HIGHEST_SOURCE_VERSION"
        assert result.decisions[0]["key"] == "e1"

    def test_decision_list_is_capped(self) -> None:
        rows = [row(f"e{i}", version="1") for i in range(MAX_DECISIONS + 50)]
        rows += [row(f"e{i}", version="2") for i in range(MAX_DECISIONS + 50)]
        result = converge(rows)
        assert len(result.decisions) <= MAX_DECISIONS

    def test_result_is_serialisable(self) -> None:
        result = converge([row(version="1"), row(version="2")])
        payload = result.as_dict()
        assert payload["kept"] == 1 and payload["superseded"] == 1
