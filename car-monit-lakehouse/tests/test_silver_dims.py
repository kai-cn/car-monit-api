"""维度 SCD2：关闭旧版、插入新版、按事件时间解析版本。

不变量（`dims.py` 模块 docstring）：
1. 同一 `dimension_id` 任一时刻只有一条 `is_current=true`；
2. `[valid_from, valid_to)` 半开区间不重叠。

这两条错了不会报错：历史事实行会被新维度覆盖，去年的流量按今年的路段归属重算，
报表口径每年都变且无法复现。
"""

from __future__ import annotations

from datetime import datetime

import pytest

from lakehouse.silver import common as C
from lakehouse.silver.dims import (
    DIMS,
    DimensionStore,
    DimCandidate,
    DimMatch,
    UNKNOWN_MATCH,
)

from .test_silver_support import silver_catalog

T1 = datetime(2026, 1, 1, 0, 0)
T2 = datetime(2026, 6, 1, 0, 0)
T3 = datetime(2026, 12, 1, 0, 0)


def store(catalog, now: datetime = T1) -> DimensionStore:
    return DimensionStore(catalog, clock=lambda: now)


def gantry_candidate(key: str = "G001", **attrs) -> DimCandidate:
    return DimCandidate(dim="dim_gantry", business_key=key, attributes=attrs)


class TestEnsure:
    def test_creates_all_dimension_tables(self, silver_catalog) -> None:
        tables = store(silver_catalog).ensure()
        assert set(tables) == set(DIMS)

    def test_create_is_idempotent(self, silver_catalog) -> None:
        first = store(silver_catalog).ensure(only=["dim_gantry"])
        second = store(silver_catalog).ensure(only=["dim_gantry"])
        assert first["dim_gantry"].schema().fields == second["dim_gantry"].schema().fields

    def test_dimension_id_is_source_system_plus_key(self, silver_catalog) -> None:
        assert gantry_candidate().dimension_id == "LAKEHOUSE:G001"


class TestApply:
    def test_first_apply_inserts_current_version(self, silver_catalog) -> None:
        result = store(silver_catalog).apply(
            "dim_gantry", [gantry_candidate(org_code="ORG01")]
        )
        assert result.inserted == 1
        rows = store(silver_catalog).rows("dim_gantry")
        assert len(rows) == 1
        assert rows[0]["is_current"] is True
        assert rows[0]["valid_to"] is None

    def test_unchanged_attributes_do_not_create_a_version(self, silver_catalog) -> None:
        s = store(silver_catalog)
        s.apply("dim_gantry", [gantry_candidate(org_code="ORG01")])
        result = s.apply("dim_gantry", [gantry_candidate(org_code="ORG01")], now=T2)
        assert result.unchanged == 1
        assert result.inserted == 0
        assert len(s.rows("dim_gantry")) == 1

    def test_changed_attributes_close_old_and_insert_new(self, silver_catalog) -> None:
        s = store(silver_catalog)
        s.apply("dim_gantry", [gantry_candidate(org_code="ORG01")])
        result = s.apply("dim_gantry", [gantry_candidate(org_code="ORG02")], now=T2)
        assert result.closed == 1 and result.inserted == 1

        rows = sorted(s.rows("dim_gantry"), key=lambda r: r["valid_from"])
        assert len(rows) == 2
        assert rows[0]["valid_to"] == T2
        assert rows[0]["is_current"] is False
        assert rows[1]["valid_from"] == T2
        assert rows[1]["is_current"] is True
        assert rows[1]["org_code"] == "ORG02"

    def test_only_one_current_version_at_any_time(self, silver_catalog) -> None:
        s = store(silver_catalog)
        for moment, org in ((T1, "A"), (T2, "B"), (T3, "C")):
            s.apply("dim_gantry", [gantry_candidate(org_code=org)], now=moment)
        rows = s.rows("dim_gantry")
        assert sum(1 for r in rows if r["is_current"]) == 1
        assert len(rows) == 3

    def test_same_batch_conflict_picks_deterministically(self, silver_catalog) -> None:
        """同一批里同 key 两份属性：按签名选，不按输入顺序（重跑会换赢家）。"""

        s = store(silver_catalog)
        a = gantry_candidate(org_code="ORG01")
        b = gantry_candidate(org_code="ORG02")
        first = s.apply("dim_gantry", [a, b])
        assert first.conflicts == 1
        chosen = s.rows("dim_gantry")[0]["org_code"]

        other = store(silver_catalog)
        other.apply("dim_gantry", [b, a], now=T1)
        assert other.rows("dim_gantry")[0]["org_code"] == chosen

    def test_unknown_key_is_skipped(self, silver_catalog) -> None:
        result = store(silver_catalog).apply("dim_gantry", [gantry_candidate(key=C.UNKNOWN)])
        assert result.inserted == 0


class TestResolve:
    def _seeded(self, silver_catalog):
        s = store(silver_catalog)
        s.apply("dim_gantry", [gantry_candidate(org_code="ORG01")], now=T1)
        s.apply("dim_gantry", [gantry_candidate(org_code="ORG02")], now=T2)
        return s.snapshot()

    def test_resolves_version_by_event_time(self, silver_catalog) -> None:
        snapshot = self._seeded(silver_catalog)
        before = DimensionStore.resolve(snapshot, "dim_gantry", "G001", datetime(2026, 3, 1))
        after = DimensionStore.resolve(snapshot, "dim_gantry", "G001", datetime(2026, 9, 1))
        assert before.row["org_code"] == "ORG01"
        assert after.row["org_code"] == "ORG02"

    def test_boundary_is_half_open(self, silver_catalog) -> None:
        """`valid_from` 含、`valid_to` 不含：T2 整点必须命中新版本。"""

        snapshot = self._seeded(silver_catalog)
        at_boundary = DimensionStore.resolve(snapshot, "dim_gantry", "G001", T2)
        assert at_boundary.row["org_code"] == "ORG02"
        assert at_boundary.version == T2

    def test_missing_key_is_unknown_match(self, silver_catalog) -> None:
        snapshot = self._seeded(silver_catalog)
        assert DimensionStore.resolve(snapshot, "dim_gantry", "G999", T2) == UNKNOWN_MATCH

    def test_unknown_sentinel_is_not_a_key(self, silver_catalog) -> None:
        snapshot = self._seeded(silver_catalog)
        assert DimensionStore.resolve(snapshot, "dim_gantry", C.UNKNOWN, T2) == UNKNOWN_MATCH

    def test_history_before_first_version_falls_back_to_earliest(self, silver_catalog) -> None:
        """历史补录早于所有版本：退回最早版本并标记非当前，不返回"没匹配"。"""

        snapshot = self._seeded(silver_catalog)
        match = DimensionStore.resolve(snapshot, "dim_gantry", "G001", datetime(2025, 1, 1))
        assert isinstance(match, DimMatch)
        assert match.matched is True
        assert match.is_current is False
        assert match.row["org_code"] == "ORG01"

    def test_none_event_time_uses_current_version(self, silver_catalog) -> None:
        snapshot = self._seeded(silver_catalog)
        match = DimensionStore.resolve(snapshot, "dim_gantry", "G001", None)
        assert match.is_current is True
        assert match.row["org_code"] == "ORG02"


class TestRefreshFromFacts:
    def test_seeds_dimension_from_fact_rows(self, silver_catalog) -> None:
        from lakehouse.silver.tables import TABLES, ensure_table

        fact = ensure_table(silver_catalog, TABLES["dwd_gantry_capture"])
        from lakehouse.silver.tables import rows_to_arrow, table_arrow_schema

        arrow = rows_to_arrow(
            TABLES["dwd_gantry_capture"],
            [
                {
                    "event_id": "e1",
                    "event_type": "GANTRY_PASS",
                    "source_system": "HUAWEI_IOTDA",
                    "source_event_type": "GantryCapture",
                    "source_key": "k1",
                    "event_time": T1,
                    "business_date": T1.date(),
                    "ingest_time": T1,
                    "gantry_id": "G001",
                    "org_code": "ORG01",
                    "quality_flags": [],
                    "is_current": True,
                    "is_deleted": False,
                    "load_date": T1.date(),
                }
            ],
            arrow_schema=table_arrow_schema(fact),
        )
        fact.append(arrow)

        s = store(silver_catalog)
        results = s.refresh_from_facts({"dwd_gantry_capture": fact}, now=T1)
        assert results["dim_gantry"].inserted == 1
        rows = s.rows("dim_gantry")
        assert rows[0]["gantry_id"] == "G001"
        assert rows[0]["org_code"] == "ORG01"

    def test_missing_fact_table_is_ignored(self, silver_catalog) -> None:
        s = store(silver_catalog)
        assert s.refresh_from_facts({}, now=T1) == {}
