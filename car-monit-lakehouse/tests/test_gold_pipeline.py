"""Gold 物化管线：9 主题产出、重算幂等、epoch 门禁、缺输入不伪装成 0。

用例分两层：

- **数值层**：每个主题的关键指标都断言具体数值（含单位换算、窗口边界、
  全省 ``*`` 行与明细行互不污染）。数值是从 09 的口径手算出来的，
  不是"跑一遍看看是多少"——后者只能证明代码没崩。
- **语义层**：幂等、epoch、缺输入。这三条错了不会报错，只会静默给出错数，
  所以每一条都配一个"改坏必须红"的用例。
"""

from __future__ import annotations

from dataclasses import replace
from datetime import date, datetime, timedelta

import pytest
from pyiceberg.exceptions import NoSuchTableError

from lakehouse.gold import compute, registry as reg, tables as gt
from lakehouse.gold.pipeline import (
    STATUS_DEGRADED,
    STATUS_EMPTY,
    STATUS_WRITTEN,
    EpochExpired,
    GoldPipeline,
    load_silver_inputs,
    lookback_days_for,
    overwrite_filter,
)

from .test_gold_support import (
    DAY,
    DAY_START,
    NOW,
    by_key,
    full_rows,
    gantry,
    gold_catalog,  # noqa: F401 - 以导入方式复用 fixture
    gold_rows,
    make_silver_table,
    toll,
)


def pipeline(catalog, **kwargs) -> GoldPipeline:
    kwargs.setdefault("clock", lambda: NOW)
    return GoldPipeline(catalog, **kwargs)


def run_full(catalog, **kwargs):
    return pipeline(catalog, **kwargs).run(business_date=DAY, rows_by_table=full_rows())


# ---------------------------------------------------------------------------
# 数值层：9 个主题
# ---------------------------------------------------------------------------


class TestAllThemesProduced:
    def test_all_9_themes_written(self, gold_catalog) -> None:
        result = run_full(gold_catalog)
        assert result.ok is True, result.degraded_tables
        assert set(result.tables) == set(reg.THEMES)
        for theme in reg.THEMES:
            outcome = result.tables[theme]
            assert outcome.status == STATUS_WRITTEN, (theme, outcome.skipped)
            assert outcome.rows > 0, theme
        assert result.total_rows == 26

    def test_rows_are_readable_from_gold_tables(self, gold_catalog) -> None:
        run_full(gold_catalog)
        for theme in reg.THEMES:
            rows = gold_rows(gold_catalog, theme)
            assert rows, theme
            for row in rows:
                assert row["business_date"] == DAY
                assert row["algorithm_version"] == compute.ALGORITHM_VERSION
                assert row["is_streaming"] is False
                assert row["quality_flag"]

    def test_gold_row_is_wide_table(self, gold_catalog) -> None:
        """一个 (窗口, 维度) 一行，多指标合并；不能一个指标一行。"""

        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_GANTRY_5M)
        window = [r for r in rows if r["window_start"] == DAY_START and r["gantry_id"] == "G1" and r["travel_direction"] == "UP"]
        assert len(window) == 1
        row = window[0]
        assert row["capture_cnt"] == 2  # g1、g2
        assert row["passenger_cnt"] == 1  # g1
        assert row["truck_cnt"] == 1  # g2


class TestGantryAndSection:
    def test_window_left_closed_right_open(self, gold_catalog) -> None:
        """00:01/00:02/00:03 落 00:00 窗口；00:06 落 00:05 窗口。"""

        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_GANTRY_5M)
        up = {r["window_start"]: r for r in rows if r["gantry_id"] == "G1" and r["travel_direction"] == "UP"}
        assert up[DAY_START]["capture_cnt"] == 2
        assert up[DAY_START + timedelta(minutes=5)]["capture_cnt"] == 1
        # 窗口终点不含：00:05:00 的事件不能落进 [00:00, 00:05)
        assert sum(1 for w in up if w == DAY_START + timedelta(minutes=5)) == 1

    def test_province_row_is_isolated_from_detail_rows(self, gold_catalog) -> None:
        """``*`` 行只放全省口径，明细行不留全省值——否则下游一加总就是两倍。"""

        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_GANTRY_5M)
        province = [r for r in rows if r["gantry_id"] == gt.ALL_SCOPE]
        detail = [r for r in rows if r["gantry_id"] != gt.ALL_SCOPE]
        assert province and detail
        for row in province:
            assert row["total_flow_cnt"] is not None
            assert row["capture_cnt"] is None
        for row in detail:
            assert row["total_flow_cnt"] is None
            assert row["capture_cnt"] is not None
        # 全省 = 该窗口全部去重事件数
        first = [r for r in province if r["window_start"] == DAY_START][0]
        assert first["total_flow_cnt"] == 3

    def test_section_aggregates_gantry_events_by_hour(self, gold_catalog) -> None:
        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_SECTION_1H)
        keyed = by_key(rows, "section_code", "travel_direction")
        assert keyed[("S1", "UP")]["capture_cnt"] == 3  # 00:01、00:02、00:06
        assert keyed[("S1", "DOWN")]["capture_cnt"] == 1
        assert keyed[("S2", "UP")]["capture_cnt"] == 1
        assert all(r["window_start"] == DAY_START for r in rows[:2])


class TestStationAndBoundary:
    def test_station_splits_entry_exit(self, gold_catalog) -> None:
        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_STATION_5M), "station_id", "passage_direction")
        assert keyed[("ST1", "ENTRY")]["capture_cnt"] == 1
        assert keyed[("ST1", "EXIT")]["capture_cnt"] == 1

    def test_boundary_approximate_flag(self, gold_catalog) -> None:
        """注册表标「近似」的指标，行上必须带 APPROX，不能冒充精确值。"""

        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_BOUNDARY_1D), "boundary_id")
        b1 = keyed[("B1",)]
        assert b1["capture_cnt"] == 3
        assert b1["distinct_vehicle_cnt"] == 2  # p1 出现两次只算一次
        assert b1["quality_flag"] == gt.QUALITY_APPROX

    def test_boundary_weight_is_province_scope(self, gold_catalog) -> None:
        """称重总量只出 ``*`` 行：Gold 表没有 weigh_point_id 维度列。"""

        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_BOUNDARY_1D), "boundary_id")
        assert keyed[(gt.ALL_SCOPE,)]["weight_kg_total"] == 20_000
        assert keyed[("B1",)]["weight_kg_total"] is None


class TestServiceArea:
    def test_on_site_uses_4h_window(self, gold_catalog) -> None:
        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_SERVICE_AREA_1H)
        on_site = [r for r in rows if r["on_site_cnt"] is not None]
        assert len(on_site) == 1
        assert on_site[0]["on_site_cnt"] == 1  # 2 进 - 1 出
        assert on_site[0]["quality_flag"] == gt.QUALITY_APPROX

    def test_avg_stay_converts_seconds_to_minutes(self, gold_catalog) -> None:
        """1800 秒 / 3 辆车 = 600 秒 = 10 分钟；写 600 就是把 10 分钟说成 10 小时。"""

        run_full(gold_catalog)
        rows = [r for r in gold_rows(gold_catalog, reg.THEME_SERVICE_AREA_1H) if r["avg_stay_minutes"] is not None]
        assert rows[0]["avg_stay_minutes"] == pytest.approx(10.0)

    def test_revenue_in_fen(self, gold_catalog) -> None:
        run_full(gold_catalog)
        rows = [r for r in gold_rows(gold_catalog, reg.THEME_SERVICE_AREA_1H) if r["revenue_fen"] is not None]
        assert rows[0]["revenue_fen"] == 5_000_000  # 分，展示层才 ÷1e6 变万元

    def test_blocked_metrics_are_absent_not_zero(self, gold_catalog) -> None:
        """三个 BLOCKED 指标不产出列也不产出 0：旧实现硬编码的 31.04/1.84/3.06 没有来源。"""

        result = run_full(gold_catalog)
        skipped = result.tables[reg.THEME_SERVICE_AREA_1H].skipped
        assert skipped["service_area.customer_average_price"] == "blocked"
        assert skipped["service_area.cash_consume_ratio"] == "blocked"
        assert skipped["service_area.electronic_payment_ratio"] == "blocked"
        assert "customer_average_price" not in gt.table_spec(reg.THEME_SERVICE_AREA_1H).metric_names()


class TestTollFee:
    def test_received_fee_excludes_reversal(self, gold_catalog) -> None:
        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D), "station_id", "org_code")
        assert keyed[("ST1", "ORG01")]["fee_fen"] == 3_000_000  # 1,000,000 + 2,000,000，不含 500,000 冲正
        assert keyed[("ST1", "ORG01")]["transaction_cnt"] == 2
        assert keyed[("ST2", "ORG02")]["fee_fen"] == 4_000_000

    def test_province_and_month_scope(self, gold_catalog) -> None:
        run_full(gold_catalog)
        province = by_key(gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D), "station_id", "org_code")[
            (gt.ALL_SCOPE, gt.ALL_SCOPE)
        ]
        assert province["province_fee_fen"] == 7_000_000
        # 本月累计 = 当日 7,000,000 + 前一日 3,500,000 + 本月早先 1,000,000
        assert province["month_income_fen"] == 11_500_000
        # 本月 / 本年（含 1 月的 8,500,000）
        assert province["month_ratio_pct"] == pytest.approx(57.5)
        assert province["car_truck_ratio"] == pytest.approx(2.0)  # 2 客 / 1 货

    def test_yoy_and_mom(self, gold_catalog) -> None:
        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D), "station_id", "org_code")
        st1 = keyed[("ST1", "ORG01")]
        assert st1["yoy_pct"] == pytest.approx((3_000_000 - 1_400_000) / 1_400_000 * 100)
        assert st1["mom_pct"] == pytest.approx((3_000_000 - 3_500_000) / 3_500_000 * 100)

    def test_missing_baseline_is_null_not_zero(self, gold_catalog) -> None:
        """基期无数据 → NULL + BASELINE_MISSING。写 0% 会被读成「与去年持平」。"""

        run_full(gold_catalog)
        st2 = by_key(gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D), "station_id", "org_code")[("ST2", "ORG02")]
        assert st2["yoy_pct"] is None
        assert st2["mom_pct"] is None
        assert st2["quality_flag"] == gt.QUALITY_BASELINE_MISSING


class TestEquipmentIncidentTrajectory:
    def test_online_rate_not_summed(self, gold_catalog) -> None:
        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_EQUIPMENT_1D), "device_type", "org_code")
        assert keyed[("GANTRY", "ORG01")]["online_rate"] == pytest.approx(1.0)
        assert keyed[("CAMERA", "ORG01")]["online_rate"] == pytest.approx(0.5)
        assert keyed[("CAMERA", "ORG01")]["completeness_rate"] == pytest.approx(1.0)
        # 全省 = 在线分钟合计 / 应在线分钟合计，不是两个比率的和
        assert keyed[(gt.ALL_SCOPE, gt.ALL_SCOPE)]["province_online_rate"] == pytest.approx(0.75)

    def test_incident_handle_minutes(self, gold_catalog) -> None:
        run_full(gold_catalog)
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_INCIDENT_1D), "section_code", "incident_type")
        assert keyed[("S1", "TYPE_A")]["incident_cnt"] == 2
        assert keyed[("S1", "TYPE_A")]["avg_handle_minutes"] == pytest.approx(15.0)  # 1800s/2
        assert keyed[(gt.ALL_SCOPE, gt.ALL_SCOPE)]["province_incident_cnt"] == 3

    def test_trajectory_complete_rate(self, gold_catalog) -> None:
        run_full(gold_catalog)
        rows = gold_rows(gold_catalog, reg.THEME_TRAJECTORY_1D)
        assert len(rows) == 1
        assert rows[0]["complete_rate"] == pytest.approx(2 / 3)
        assert rows[0]["distinct_vehicle_cnt"] == 2


# ---------------------------------------------------------------------------
# 语义层：幂等
# ---------------------------------------------------------------------------


def _snapshot(catalog) -> dict[str, list[tuple]]:
    """把 9 张表的内容压成可比对的元组集合（不含 computed_at 这类运行元数据）。"""

    out: dict[str, list[tuple]] = {}
    for theme in reg.THEMES:
        out[theme] = _rows_of(catalog, theme)
    return out


def _rows_of(catalog, theme: str, day: date | None = None) -> list[tuple]:
    spec = gt.table_spec(theme)
    columns = [c for c in spec.column_names if c != "computed_at"]
    rows = gold_rows(catalog, theme)
    if day is not None:
        rows = [row for row in rows if row["business_date"] == day]
    return sorted(tuple(row[c] for c in columns) for row in rows)


class TestIdempotency:
    def test_recompute_same_window_is_identical(self, gold_catalog) -> None:
        run_full(gold_catalog)
        first = _snapshot(gold_catalog)
        run_full(gold_catalog)
        assert _snapshot(gold_catalog) == first

    def test_recompute_removes_stale_rows(self, gold_catalog) -> None:
        """第二次算出的行更少时，旧行必须消失，不能靠 upsert 留下来。"""

        pipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
        before = len(gold_rows(gold_catalog, reg.THEME_GANTRY_5M))
        reduced = {"dwd_gantry_capture": [gantry("g1", 1)]}
        pipeline(gold_catalog).run(business_date=DAY, rows_by_table=reduced)
        after = gold_rows(gold_catalog, reg.THEME_GANTRY_5M)
        assert len(after) < before
        assert {r["gantry_id"] for r in after} == {"G1", gt.ALL_SCOPE}

    def test_recompute_empty_day_clears_rows(self, gold_catalog) -> None:
        pipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
        result = pipeline(gold_catalog).run(
            business_date=DAY, rows_by_table={"dwd_gantry_capture": []}, themes=[reg.THEME_GANTRY_5M]
        )
        assert result.tables[reg.THEME_GANTRY_5M].status == STATUS_EMPTY
        assert gold_rows(gold_catalog, reg.THEME_GANTRY_5M) == []

    def test_other_days_are_untouched(self, gold_catalog) -> None:
        """重算 D 日不能删掉 D-1 日的行（过滤器必须带 business_date 边界）。"""

        yesterday = DAY - timedelta(days=1)
        pipeline(gold_catalog).run(business_date=yesterday, rows_by_table=full_rows())
        keep = {theme: _rows_of(gold_catalog, theme, yesterday) for theme in reg.THEMES}
        pipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
        for theme in reg.THEMES:
            assert _rows_of(gold_catalog, theme, yesterday) == keep[theme], theme

    def test_overwrite_filter_covers_shanghai_day(self) -> None:
        spec = gt.table_spec(reg.THEME_GANTRY_5M)
        expr = str(overwrite_filter(spec, DAY))
        assert "business_date" in expr and "window_start" in expr
        # 断言语义值而不是字符串形态：pyiceberg 把 TimestampLiteral 渲染成
        # epoch 微秒（``TimestampLiteral(1796918400000000)``），不是 ISO 时间。
        # 用整数减法换算，避免 float 在 1e15 量级的精度争议。
        start = compute.shanghai_midnight_utc(DAY)
        epoch = datetime(1970, 1, 1)
        start_micros = (start - epoch) // timedelta(microseconds=1)
        end_micros = (start + timedelta(days=1) - epoch) // timedelta(microseconds=1)
        assert f"TimestampLiteral({start_micros})" in expr  # 上海零点 = 前一天 16:00Z
        assert f"TimestampLiteral({end_micros})" in expr

    def test_computed_at_advances_on_rerun(self, gold_catalog) -> None:
        pipeline(gold_catalog, clock=lambda: NOW).run(business_date=DAY, rows_by_table=full_rows())
        later = NOW + timedelta(hours=1)
        pipeline(gold_catalog, clock=lambda: later).run(business_date=DAY, rows_by_table=full_rows())
        assert {r["computed_at"] for r in gold_rows(gold_catalog, reg.THEME_GANTRY_5M)} == {later}


# ---------------------------------------------------------------------------
# 语义层：epoch 门禁
# ---------------------------------------------------------------------------


class TestEpochFencing:
    def test_postgres_epoch_source_reads_active_lease(self, monkeypatch) -> None:
        import sys
        from types import SimpleNamespace

        from lakehouse.gold.epoch import postgres_epoch_source

        observed = {}

        class Cursor:
            def execute(self, query, params):
                observed["query"] = query
                observed["params"] = params

            def fetchone(self):
                return (17,)

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

        class Connection:
            def cursor(self):
                return Cursor()

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

        def connect(dsn, connect_timeout):
            observed["dsn"] = dsn
            observed["timeout"] = connect_timeout
            return Connection()

        monkeypatch.setitem(sys.modules, "psycopg", SimpleNamespace(connect=connect))
        assert postgres_epoch_source("postgresql://test")() == 17
        assert observed["params"] == ("metrics-materializer",)
        assert "lease_until > now()" in observed["query"]
        assert observed["timeout"] == 3

    def test_postgres_epoch_source_returns_none_for_expired_or_missing_lease(self, monkeypatch) -> None:
        import sys
        from types import SimpleNamespace

        from lakehouse.gold.epoch import postgres_epoch_source

        class Cursor:
            def execute(self, *_args):
                return None

            def fetchone(self):
                return None

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

        class Connection:
            def cursor(self):
                return Cursor()

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

        monkeypatch.setitem(
            sys.modules,
            "psycopg",
            SimpleNamespace(connect=lambda *_args, **_kwargs: Connection()),
        )
        assert postgres_epoch_source("postgresql://test")() is None

    def test_stale_epoch_rejected_before_write(self, gold_catalog) -> None:
        pipe = pipeline(gold_catalog, epoch_source=lambda: 7)
        with pytest.raises(EpochExpired, match="落后"):
            pipe.run(business_date=DAY, rows_by_table=full_rows(), epoch=6)
        # 守卫在 ensure_gold_tables 之前：过期 leader 连建表都不做（DDL 也是写），
        # 所以"没写"的表现可能是"表根本不存在"，比"表空"更彻底。
        try:
            rows = gold_rows(gold_catalog, reg.THEME_GANTRY_5M)
        except NoSuchTableError:
            rows = []
        assert rows == []

    def test_current_epoch_allowed(self, gold_catalog) -> None:
        pipe = pipeline(gold_catalog, epoch_source=lambda: 7)
        result = pipe.run(business_date=DAY, rows_by_table=full_rows(), epoch=7)
        assert result.ok and result.epoch == 7
        assert gold_rows(gold_catalog, reg.THEME_GANTRY_5M)

    def test_unreadable_epoch_fails_closed(self, gold_catalog) -> None:
        """读不到 leader epoch 时同样拒绝：宁可这次不写，也不要两个 leader 都写。"""

        pipe = pipeline(gold_catalog, epoch_source=lambda: None)
        with pytest.raises(EpochExpired, match="fail-closed"):
            pipe.run(business_date=DAY, rows_by_table=full_rows(), epoch=7)

    def test_epoch_rechecked_before_each_table(self, gold_catalog) -> None:
        """一次 run 可能跑几十分钟；换 leader 发生在中途是常态，必须逐表复检。"""

        values = [5, 5] + [6] * 32  # 开始 + 第一张表提交 → 5；第二张表起 → 6
        calls = {"n": 0}

        def source() -> int:
            value = values[min(calls["n"], len(values) - 1)]
            calls["n"] += 1
            return value

        pipe = pipeline(gold_catalog, epoch_source=source)
        with pytest.raises(EpochExpired):
            pipe.run(business_date=DAY, rows_by_table=full_rows(), epoch=5)

        assert gold_rows(gold_catalog, reg.THEME_GANTRY_5M), "第一张表应已提交"
        assert gold_rows(gold_catalog, reg.THEME_STATION_5M) == [], "换 leader 后不得再写"

    def test_no_epoch_source_means_offline_single_writer(self, gold_catalog) -> None:
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows(), epoch=1)
        assert result.ok
        assert result.epoch == 1


# ---------------------------------------------------------------------------
# 语义层：缺输入不伪装成 0
# ---------------------------------------------------------------------------


class TestMissingInput:
    def test_missing_table_degrades_and_does_not_write(self, gold_catalog) -> None:
        rows = full_rows()
        rows.pop("dwd_toll_transaction")
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=rows)

        outcome = result.tables[reg.THEME_TOLL_FEE_1D]
        assert outcome.status == STATUS_DEGRADED
        assert "缺表" in outcome.skipped["toll.summary.received_fee"]
        assert result.ok is False
        assert reg.THEME_TOLL_FEE_1D in result.degraded_tables
        # 关键：一行都没有，而不是一堆 0
        assert gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D) == []

    def test_missing_column_is_not_zero(self, gold_catalog) -> None:
        """营收表缺金额列：整表记 INPUT_MISSING，不填 0。

        第三轮起营收来自 `dwd_service_area_revenue`（独立日粒度事实表），
        所以"缺列"要在那张表上造——在抓拍表上删列已经不构成缺口了，
        这正是 ADR-068 想消除的歧义。
        """

        rows = full_rows()
        for row in rows["dwd_service_area_revenue"]:
            row.pop("revenue_fen", None)
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=rows)

        outcome = result.tables[reg.THEME_SERVICE_AREA_1H]
        assert outcome.status == STATUS_DEGRADED
        assert "缺字段" in outcome.skipped["service_area.yesterday_revenue"]
        assert gold_rows(gold_catalog, reg.THEME_SERVICE_AREA_1H) == []

    def test_missing_revenue_table_is_not_zero(self, gold_catalog) -> None:
        """营收表整张不存在（当前生产状态）→ INPUT_MISSING，不是"营收为 0"。"""

        rows = full_rows()
        rows.pop("dwd_service_area_revenue")
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=rows)

        outcome = result.tables[reg.THEME_SERVICE_AREA_1H]
        assert outcome.status == STATUS_DEGRADED
        assert "缺表" in outcome.skipped["service_area.yesterday_revenue"]
        assert gold_rows(gold_catalog, reg.THEME_SERVICE_AREA_1H) == []

    def test_degraded_run_keeps_previous_data(self, gold_catalog) -> None:
        """缺输入时**不删**旧数据：删掉等于用"没有数据"覆盖"上一次的真数据"。"""

        pipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
        before = _snapshot(gold_catalog)[reg.THEME_TOLL_FEE_1D]

        rows = full_rows()
        rows.pop("dwd_toll_transaction")
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=rows)
        assert result.tables[reg.THEME_TOLL_FEE_1D].status == STATUS_DEGRADED
        assert _snapshot(gold_catalog)[reg.THEME_TOLL_FEE_1D] == before

    def test_degraded_reason_names_the_table(self, gold_catalog) -> None:
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table={})
        assert set(result.degraded_tables) == set(reg.THEMES)
        # skipped_metrics 里混着 blocked（等 T-05）与 deprecated（指标退役），
        # 它们不是"缺输入"，不该被这条断言波及；只查 INPUT_MISSING 那一类。
        missing = {k: v for k, v in result.skipped_metrics.items() if v.startswith("INPUT_MISSING")}
        assert missing, "空输入下必须有 INPUT_MISSING，否则降级原因没被记录"
        assert all("缺表" in reason for reason in missing.values())

    def test_zero_events_is_empty_not_degraded(self, gold_catalog) -> None:
        """输入齐全但没有事件 → EMPTY（业务归零是事实），不能记成 DEGRADED。"""

        rows = {name: [] for name in full_rows()}
        result = pipeline(gold_catalog).run(business_date=DAY, rows_by_table=rows)
        for theme in reg.THEMES:
            assert result.tables[theme].status == STATUS_EMPTY, theme
        assert result.ok is True
        assert result.total_rows == 0


# ---------------------------------------------------------------------------
# 读取路径：真的从 lh_silver 读（不 import lakehouse.silver）
# ---------------------------------------------------------------------------


class TestSilverReadPath:
    def test_reads_silver_tables_from_catalog(self, gold_catalog) -> None:
        rows = full_rows()
        make_silver_table(gold_catalog, "dwd_gantry_capture", rows["dwd_gantry_capture"])
        make_silver_table(gold_catalog, "dwd_station_capture", rows["dwd_station_capture"])

        result = pipeline(gold_catalog).run(business_date=DAY, themes=[reg.THEME_GANTRY_5M, reg.THEME_STATION_5M])
        assert result.tables[reg.THEME_GANTRY_5M].status == STATUS_WRITTEN
        assert result.tables[reg.THEME_STATION_5M].status == STATUS_WRITTEN
        assert len(gold_rows(gold_catalog, reg.THEME_GANTRY_5M)) == 7

    def test_missing_silver_tables_are_reported(self, gold_catalog) -> None:
        inputs = load_silver_inputs(gold_catalog, business_date=DAY)
        assert "dwd_gantry_capture" in inputs.missing_tables
        assert inputs.rows_by_table == {}
        assert inputs.lookback_days == 366

    def test_partition_predicate_excludes_other_days(self, gold_catalog) -> None:
        rows = full_rows()
        make_silver_table(gold_catalog, "dwd_gantry_capture", rows["dwd_gantry_capture"])
        inputs = load_silver_inputs(gold_catalog, business_date=DAY, tables=["dwd_gantry_capture"])
        assert len(inputs.rows_by_table["dwd_gantry_capture"]) == 5
        # 业务日之外（环比基期在 -1 天）不在默认读取窗口内
        assert all(row["business_date"] == DAY for row in inputs.rows_by_table["dwd_gantry_capture"])

    def test_lookback_covers_yoy(self, gold_catalog) -> None:
        make_silver_table(gold_catalog, "dwd_toll_transaction", full_rows()["dwd_toll_transaction"])
        inputs = load_silver_inputs(gold_catalog, business_date=DAY, tables=["dwd_toll_transaction"])
        # 同比要回看 366 天，否则基期行读不到 → 全列 BASELINE_MISSING（"读漏"被当成"没数据"）
        assert inputs.lookback_days == 366
        days = {row["business_date"] for row in inputs.rows_by_table["dwd_toll_transaction"]}
        assert DAY - timedelta(days=365) in days

    def test_end_to_end_from_silver(self, gold_catalog) -> None:
        """走完整读取路径：yoy/mom 基期必须真的被读进来。"""

        make_silver_table(gold_catalog, "dwd_toll_transaction", full_rows()["dwd_toll_transaction"])
        result = pipeline(gold_catalog).run(business_date=DAY, themes=[reg.THEME_TOLL_FEE_1D])
        assert result.tables[reg.THEME_TOLL_FEE_1D].status == STATUS_WRITTEN
        keyed = by_key(gold_rows(gold_catalog, reg.THEME_TOLL_FEE_1D), "station_id", "org_code")
        assert keyed[("ST1", "ORG01")]["yoy_pct"] == pytest.approx(114.2857, rel=1e-4)

    def test_extra_silver_columns_do_not_break_reads(self, gold_catalog) -> None:
        """Silver 多一列（可空演进）不应让 Gold 失败。"""

        rows = full_rows()
        for row in rows["dwd_gantry_capture"]:
            row["brand_new_column"] = "x"
        make_silver_table(gold_catalog, "dwd_gantry_capture", rows["dwd_gantry_capture"])
        result = pipeline(gold_catalog).run(business_date=DAY, themes=[reg.THEME_GANTRY_5M])
        assert result.tables[reg.THEME_GANTRY_5M].status == STATUS_WRITTEN


class TestHelpers:
    def test_lookback_is_max_not_sum(self) -> None:
        registry = reg.default_metric_registry()
        toll_metrics = registry.metrics_for_theme(reg.THEME_TOLL_FEE_1D)
        assert lookback_days_for(toll_metrics) == 366

    def test_theme_normalisation_in_result(self, gold_catalog) -> None:
        result = run_full(gold_catalog)
        assert result.table("lh_gold.dws_toll_fee_1d").rows > 0
        with pytest.raises(reg.MetricRegistryError):
            result.table("dws_nope")

    def test_result_as_dict_is_serialisable(self, gold_catalog) -> None:
        payload = run_full(gold_catalog).as_dict()
        assert payload["businessDate"] == "2026-12-11"
        assert payload["ok"] is True
        assert payload["totalRows"] == 26
        assert len(payload["tables"]) == 9
