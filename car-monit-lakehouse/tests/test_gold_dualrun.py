"""双跑比对（`gold/dualrun.py`）的用例。

分四组：

1. `parse_tolerance` —— CSV 的 `阈值规则` 语法（02 §10.2）。**拼错必须抛错**，
   不能静默跳过：跳过等于那个指标永久退出双跑，而报告还是绿的。
2. `diff_within` —— 逐格容差判定。重点在 NULL：``None`` 与 ``0`` 不是一回事。
3. `compare_table` —— 纯函数层：行键差、数值差、Top-N 集合、版本错配。
4. `compare_day` —— 端到端：先物化再双跑应当 PASS；改坏一个数必须红。
5. `compare_range` —— 定时化入口：多日汇总、失败日定位、异常跳过仍判 FAIL。
"""

from __future__ import annotations

from datetime import date, datetime

import pytest

from lakehouse.gold import dualrun, registry as reg
from lakehouse.gold.dualrun import (
    DualRunError,
    Tolerance,
    diff_within,
    parse_tolerance,
)
from lakehouse.gold.pipeline import GoldPipeline
from lakehouse.gold.tables import GOLD_TABLES, ensure_gold_tables, rows_to_arrow, table_spec
from tests.test_gold_support import full_rows, gold_catalog, gold_rows  # noqa: F401 - 以导入方式复用 fixture

DAY = date(2026, 12, 11)
NOW = datetime(2026, 12, 11, 12, 0, 0)


# ---------------------------------------------------------------------------
# 1. 规则解析
# ---------------------------------------------------------------------------


class TestParseTolerance:
    def test_exact(self):
        tol = parse_tolerance("exact")
        assert (tol.kind, tol.arg) == ("exact", 0.0)
        assert tol.comparable

    @pytest.mark.parametrize(
        ("rule", "kind", "arg"),
        [
            ("abs:0.1", "abs", 0.1),
            ("pp:0.01", "pp", 0.01),
            ("rel:1", "rel", 1.0),
            ("topn:0.99", "topn", 0.99),
        ],
    )
    def test_parameterised(self, rule, kind, arg):
        tol = parse_tolerance(rule)
        assert (tol.kind, tol.arg) == (kind, arg)
        assert tol.comparable

    @pytest.mark.parametrize("rule", ["blocked", "none", "sla:04-§5"])
    def test_non_comparable(self, rule):
        tol = parse_tolerance(rule)
        assert not tol.comparable
        assert tol.raw == rule

    def test_sla_keeps_argument_verbatim(self):
        # `sla:04-§5` 里既有冒号又有中文，按第一个冒号切才能完整保留。
        assert parse_tolerance("sla:04-§5").kind == "sla"

    def test_blank_raises(self):
        with pytest.raises(DualRunError, match="为空"):
            parse_tolerance("   ")

    def test_unknown_kind_raises(self):
        with pytest.raises(DualRunError, match="未知阈值规则类型"):
            parse_tolerance("foo:1")

    def test_topn_without_argument_raises(self):
        with pytest.raises(DualRunError, match="缺参数"):
            parse_tolerance("topn")

    def test_topn_out_of_range_raises(self):
        with pytest.raises(DualRunError, match="\\(0,1\\]"):
            parse_tolerance("topn:1.5")

    def test_negative_abs_raises(self):
        with pytest.raises(DualRunError, match="不得为负"):
            parse_tolerance("abs:-1")

    def test_every_rule_in_the_csv_parses(self):
        """CSV 里现存的每一种规则都必须能解析——包括中文阈值列对应的写法。"""

        registry = reg.default_metric_registry()
        seen = set()
        for metric in registry.metrics_for_layer(reg.LAYER_GOLD):
            rule = metric.definition.tolerance_rule
            seen.add(rule)
            parse_tolerance(rule)  # 不抛错即通过
        assert "exact" in seen and "blocked" in seen


# ---------------------------------------------------------------------------
# 2. 逐格容差
# ---------------------------------------------------------------------------


class TestDiffWithin:
    def test_exact_equal(self):
        assert diff_within(Tolerance("exact", "exact", 0.0), 100.0, 100.0) == (True, 0.0)

    def test_exact_off_by_half_a_cent_fails(self):
        ok, diff = diff_within(Tolerance("exact", "exact", 0.0), 100.0, 100.5)
        assert not ok and diff == pytest.approx(0.5)

    def test_abs_boundary_inclusive(self):
        tol = parse_tolerance("abs:0.1")
        assert diff_within(tol, 10.0, 10.1)[0] is True
        assert diff_within(tol, 10.0, 10.11)[0] is False

    def test_pp_boundary(self):
        tol = parse_tolerance("pp:0.01")
        assert diff_within(tol, 99.99, 100.0)[0] is True
        assert diff_within(tol, 99.98, 100.0)[0] is False

    def test_rel_uses_larger_magnitude_as_base(self):
        tol = parse_tolerance("rel:1")
        # 基数取两侧较大者 101 → 1/101 = 0.99% ≤ 1%，达标
        assert diff_within(tol, 100.0, 101.0)[0] is True
        # 100 → 102：2/102 = 1.96% > 1%，超标
        assert diff_within(tol, 100.0, 102.0)[0] is False
        # 反向也成立（差的方向不影响）
        assert diff_within(tol, 102.0, 100.0)[0] is False

    def test_rel_with_zero_base_passes(self):
        assert diff_within(parse_tolerance("rel:1"), 0.0, 0.0)[0] is True

    def test_both_null_is_equal(self):
        assert diff_within(parse_tolerance("exact"), None, None) == (True, None)

    def test_null_versus_value_is_a_difference(self):
        # 一边"不知道"、一边"有数"，说明两次求值对"这条观测是否存在"判断不同。
        ok, diff = diff_within(parse_tolerance("exact"), None, 0.0)
        assert ok is False and diff is None

    def test_topn_is_not_a_cell_rule(self):
        with pytest.raises(DualRunError, match="不是逐格比对类型"):
            diff_within(parse_tolerance("topn:0.99"), 1.0, 1.0)


# ---------------------------------------------------------------------------
# 3. 纯函数层比对
# ---------------------------------------------------------------------------


def _metric(metric_id: str) -> reg.Metric:
    registry = reg.default_metric_registry()
    for metric in registry.metrics_for_layer(reg.LAYER_GOLD):
        if metric.metric_id == metric_id:
            return metric
    raise AssertionError(f"注册表里没有 {metric_id}")


def _row(spec, *, window, **dims_and_metrics):
    values = {
        "window_start": window,
        "window_end": window,
        "business_date": DAY,
        "computed_at": NOW,
        "algorithm_version": "gold-batch-v1",
        "is_streaming": False,
        "quality_flag": "OK",
    }
    for column in spec.dims:
        values[column.name] = dims_and_metrics.pop(column.name, "*")
    for column in spec.metrics:
        values[column.name] = dims_and_metrics.pop(column.name, 0)
    values.update(dims_and_metrics)
    return values


class TestCompareTable:
    def test_identical_rows_pass(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        rows = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=10)]
        result = dualrun.compare_table(spec, rows, rows, metrics=metrics)
        assert result.ok
        assert result.metrics[0].compared == 1
        assert result.metrics[0].max_abs_diff == 0.0

    def test_value_beyond_tolerance_is_reported(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=10)]
        fresh = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=11)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert not result.ok
        assert result.metrics[0].failed == 1
        assert result.metrics[0].samples[0].key == (NOW, "G1", "*")

    def test_recomputed_row_missing_from_table(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored: list[dict] = []
        fresh = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=1)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert not result.ok
        assert result.missing_in_stored == [(NOW, "G1", "*")]

    def test_row_left_behind_in_table(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored = [_row(spec, window=NOW, gantry_id="GHOST", capture_cnt=3)]
        result = dualrun.compare_table(spec, stored, [], metrics=metrics)
        assert not result.ok
        assert result.extra_in_stored == [(NOW, "GHOST", "*")]

    def test_null_versus_zero_fails(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=None)]
        fresh = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=0)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert not result.ok
        assert result.metrics[0].failed == 1

    def test_blocked_metric_is_skipped_not_compared(self):
        spec = table_spec(reg.THEME_SERVICE_AREA_1H)
        blocked = _metric("service_area.customer_average_price")
        result = dualrun.compare_table(spec, [], [], metrics=[blocked])
        assert result.ok
        assert "service_area.customer_average_price" in result.skipped

    def test_shared_column_is_compared_once(self):
        """`capture_cnt` 被 `traffic.flow.series` 与 `traffic.rank.gantry` 共用，
        但表里只有一列。比两次会把同一处差异记成两处。"""

        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series"), _metric("traffic.rank.gantry")]
        stored = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=10)]
        fresh = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=12)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        compared_columns = [m.column for m in result.metrics] + [r.column for r in result.ranks]
        assert compared_columns.count("capture_cnt") == 1

    def test_algorithm_version_mismatch_is_explained(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=10, algorithm_version="v0")]
        fresh = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=10)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert result.ok  # 数值一样，不算差异
        assert result.algorithm_versions == {"v0": 1}
        # 但 compare_day 会补一条 note（见 TestCompareDay）
        assert any("v0" in n for n in result.notes) is False

    def test_sample_limit_bounds_the_report(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.flow.series")]
        stored = [_row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=1) for i in range(50)]
        fresh = [_row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=9) for i in range(50)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics, sample_limit=5)
        assert result.metrics[0].failed == 50
        assert len(result.metrics[0].samples) == 5


class TestCompareRank:
    def test_same_order_passes(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.rank.gantry")]
        rows = [
            _row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=100 - i) for i in range(12)
        ]
        result = dualrun.compare_table(spec, rows, rows, metrics=metrics)
        assert result.ok
        assert result.ranks[0].worst_overlap == 1.0

    def test_top_of_the_ranking_changed_fails(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.rank.gantry")]
        stored = [
            _row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=100 - i) for i in range(12)
        ]
        fresh = [
            _row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=(1000 if i == 11 else 100 - i))
            for i in range(12)
        ]
        # G11（原第 12）顶到第一、G9（原第 10）被挤出前十 → 集合只剩 9/10 重合
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert not result.ok
        assert result.ranks[0].failed_windows
        assert result.ranks[0].failed_windows[0]["overlap"] == pytest.approx(0.9)

    def test_ties_are_broken_deterministically(self):
        """并列值必须按维度键定序，否则两次读取顺序随机，双跑永远红。"""

        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.rank.gantry")]
        rows = [_row(spec, window=NOW, gantry_id=f"G{i}", capture_cnt=50) for i in range(15)]
        forward = dualrun.compare_table(spec, rows, rows, metrics=metrics)
        backward = dualrun.compare_table(spec, list(reversed(rows)), rows, metrics=metrics)
        assert forward.ok and backward.ok

    def test_window_missing_on_one_side_fails(self):
        spec = table_spec(reg.THEME_GANTRY_5M)
        metrics = [_metric("traffic.rank.gantry")]
        stored = [_row(spec, window=NOW, gantry_id="G1", capture_cnt=5)]
        fresh = [_row(spec, window=NOW.replace(hour=13), gantry_id="G1", capture_cnt=5)]
        result = dualrun.compare_table(spec, stored, fresh, metrics=metrics)
        assert not result.ok
        assert result.missing_in_stored and result.extra_in_stored


# ---------------------------------------------------------------------------
# 4. 端到端
# ---------------------------------------------------------------------------


class TestCompareDay:
    def test_freshly_materialised_day_passes(self, gold_catalog):
        """物化完立刻双跑：应当 0 差异。这条同时验证"重算路径"与"写入路径"用的是同一套求值。"""

        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        report = dualrun.compare_day(gold_catalog, DAY, rows_by_table=full_rows())
        assert report.ok, report.as_dict()
        assert report.total_diffs == 0
        assert report.failed_tables == ()

    def test_algorithm_version_mismatch_is_noted(self, gold_catalog):
        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        report = dualrun.compare_day(
            gold_catalog,
            DAY,
            rows_by_table=full_rows(),
            algorithm_version="gold-batch-v999",
        )
        # 重算用 v999、表里是 v1：数值可能一样，但必须留下版本说明
        notes = [n for t in report.tables.values() for n in t.notes]
        assert any("gold-batch-v999" in n for n in notes)
        assert any("gold-batch-v1" in n for n in notes)

    def test_missing_table_shows_every_row_as_missing(self, gold_catalog):
        report = dualrun.compare_day(
            gold_catalog, DAY, rows_by_table=full_rows(), themes=[reg.THEME_GANTRY_5M]
        )
        comparison = report.tables[reg.THEME_GANTRY_5M]
        assert comparison.stored_rows == 0
        assert comparison.recomputed_rows > 0
        assert comparison.missing_in_stored
        assert not report.ok

    def test_streaming_rows_are_excluded(self, gold_catalog):
        """流式行是未闭合窗口的中间结果，与批式重算比没有意义。"""

        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        spec = table_spec(reg.THEME_GANTRY_5M)
        table = gold_catalog.load_table(spec.identifier)
        streaming = _row(
            spec,
            window=datetime(2026, 12, 11, 11, 55),
            gantry_id="STREAM",
            capture_cnt=999,
            is_streaming=True,
        )
        table.append(rows_to_arrow(spec, [streaming]))

        stored = dualrun._read_stored(gold_catalog, spec, DAY)
        assert all(not row["is_streaming"] for row in stored)
        assert "STREAM" not in {row["gantry_id"] for row in stored}

    def test_doctored_value_turns_the_report_red(self, gold_catalog):
        """把表里一个数改大，双跑必须指出是哪个指标的哪一行。"""

        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        spec = table_spec(reg.THEME_GANTRY_5M)
        table = gold_catalog.load_table(spec.identifier)
        existing = [r for r in gold_rows(gold_catalog, spec.name) if r["business_date"] == DAY]
        assert existing
        target = existing[0]
        target["capture_cnt"] = (target["capture_cnt"] or 0) + 7

        from pyiceberg.expressions import EqualTo

        table.overwrite(
            rows_to_arrow(spec, [target]),
            overwrite_filter=EqualTo("window_start", target["window_start"]),
        )

        report = dualrun.compare_day(gold_catalog, DAY, rows_by_table=full_rows())
        assert not report.ok
        failed = [m for t in report.tables.values() for m in t.metrics if not m.ok]
        assert failed, "改大了一个数，双跑却是绿的"
        assert any(m.column == "capture_cnt" for m in failed)

    def test_degraded_table_is_skipped_not_failed(self, gold_catalog):
        """缺输入的表这一轮本来就不写，表里"没行"是设计如此，不是丢数据。

        这条守的是双跑最容易犯的错：把"按设计跳过"报成"少 1 行"，
        于是每天双跑都红，几周后没人再看它。
        """

        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        degraded_input = full_rows()
        degraded_input.pop("dwd_service_area_revenue")

        report = dualrun.compare_day(gold_catalog, DAY, rows_by_table=degraded_input)
        comparison = report.tables[reg.THEME_SERVICE_AREA_1H]
        assert comparison.ok
        assert any("DEGRADED" in note for note in comparison.notes)
        assert "service_area.yesterday_revenue" in comparison.skipped
        assert report.ok

    def test_all_gold_tables_are_covered(self, gold_catalog):
        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        report = dualrun.compare_day(gold_catalog, DAY, rows_by_table=full_rows())
        assert set(report.tables) == {spec.name for spec in GOLD_TABLES}

    def test_ensure_tables_then_compare_empty_day(self, gold_catalog):
        """表建好但该日没写过：重算若有行，全部算 missing。"""

        ensure_gold_tables(gold_catalog)
        report = dualrun.compare_day(
            gold_catalog, DAY, rows_by_table={}, themes=[reg.THEME_BOUNDARY_1D]
        )
        comparison = report.tables[reg.THEME_BOUNDARY_1D]
        assert comparison.stored_rows == 0
        assert comparison.recomputed_rows == 0
        assert comparison.ok



# ---------------------------------------------------------------------------
# 5. compare_range —— 定时化入口（区间汇总）
# ---------------------------------------------------------------------------


class TestCompareRange:
    def test_two_days_both_pass(self, gold_catalog):
        """物化两天 → 区间双跑应全绿。"""

        d1, d2 = DAY, date(2026, 12, 12)
        for day in (d1, d2):
            GoldPipeline(gold_catalog).run(day, rows_by_table=full_rows())

        report = dualrun.compare_range(
            gold_catalog, d1, d2,
            rows_by_table={d1: full_rows(), d2: full_rows()},
        )
        assert report.ok
        assert len(report.days) == 2
        assert report.total_diffs == 0
        assert report.failed_days == ()
        assert "PASS" in report.to_markdown()

    def test_one_bad_day_makes_range_fail(self, gold_catalog, monkeypatch):
        """某天 report 不 OK → 区间 FAIL，failed_days 精确指出是哪天。"""

        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        good = dualrun.compare_day(
            gold_catalog, DAY, rows_by_table=full_rows()
        )
        assert good.ok
        # 构造一个失败报告：某张表多出一行（GHOST），必然 FAIL
        spec = table_spec(reg.THEME_GANTRY_5M)
        bad_table = dualrun.compare_table(
            spec,
            [_row(spec, window=NOW, gantry_id="GHOST", capture_cnt=1)],
            [],
            metrics=[_metric("traffic.flow.series")],
        )
        assert not bad_table.ok
        bad = dualrun.DualRunReport(
            business_date=date(2026, 12, 12),
            computed_at=NOW,
            algorithm_version=good.algorithm_version,
            tables={spec.name: bad_table},
        )
        assert not bad.ok

        def fake(catalog, day, **kwargs):
            return good if day == DAY else bad

        monkeypatch.setattr(dualrun, "compare_day", fake)
        report = dualrun.compare_range(gold_catalog, DAY, date(2026, 12, 12))
        assert not report.ok
        assert report.failed_days == ("2026-12-12",)
        assert report.total_diffs == bad.total_diffs
        assert "FAIL" in report.to_markdown()

    def test_skip_errors_records_but_continues(self, gold_catalog, monkeypatch):
        """on_error 返回 True 时跳过坏日继续，但整批仍 FAIL。"""

        calls: list[date] = []
        real = dualrun.compare_day

        def flaky(catalog, day, **kwargs):
            if day == date(2026, 12, 12):
                raise RuntimeError("临时故障")
            return real(catalog, day, **kwargs)

        monkeypatch.setattr(dualrun, "compare_day", flaky)

        def on_error(day: date, exc: Exception) -> bool:
            calls.append(day)
            return True

        report = dualrun.compare_range(
            gold_catalog, DAY, date(2026, 12, 12),
            rows_by_table={DAY: full_rows(), date(2026, 12, 12): full_rows()},
            on_error=on_error,
        )
        assert calls == [date(2026, 12, 12)]
        assert len(report.days) == 1
        assert "2026-12-12" in report.errors
        assert not report.ok  # 跳过不等于通过

    def test_error_bubbles_without_callback(self, gold_catalog, monkeypatch):
        """没给 on_error 时异常直接冒泡（默认严格，不静默吞错）。"""

        def boom(catalog, day, **kwargs):
            raise RuntimeError("boom")

        monkeypatch.setattr(dualrun, "compare_day", boom)
        with pytest.raises(RuntimeError, match="boom"):
            dualrun.compare_range(gold_catalog, DAY, DAY)

    def test_reversed_range_rejected(self, gold_catalog):
        with pytest.raises(ValueError, match="早于"):
            dualrun.compare_range(gold_catalog, date(2026, 12, 12), DAY)

    def test_as_dict_shape(self, gold_catalog):
        GoldPipeline(gold_catalog).run(DAY, rows_by_table=full_rows())
        report = dualrun.compare_range(
            gold_catalog, DAY, DAY,
            rows_by_table={DAY: full_rows()},
        )
        body = report.as_dict()
        assert body["start"] == DAY.isoformat()
        assert body["end"] == DAY.isoformat()
        assert body["ok"] is True
        assert body["days"][0]["businessDate"] == DAY.isoformat()
