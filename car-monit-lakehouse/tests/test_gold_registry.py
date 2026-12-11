"""指标注册表门禁：35 个指标可解析、有实现、口径只来自 CSV。

这些用例的价值不在"能过"，而在**改坏会红**：
去掉一行 CSV、私造一个指标、给指标硬编码一个阈值、把 blocked 指标改成可计算，
都必须当场失败。否则"35 个指标都有实现"只是句口号。
"""

from __future__ import annotations

import csv
from dataclasses import fields, replace
from pathlib import Path

import pytest

from lakehouse.gold import registry as reg
from lakehouse.gold import tables as gt

CSV_PATH = reg.default_registry_path()


def _read_rows(path: Path) -> list[dict[str, str]]:
    with path.open(encoding="utf-8-sig", newline="") as fh:
        return list(csv.DictReader(fh))


def _write_rows(path: Path, rows: list[dict[str, str]]) -> Path:
    with path.open("w", encoding="utf-8-sig", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    return path


@pytest.fixture(scope="module")
def registry() -> reg.MetricRegistry:
    return reg.default_metric_registry()


class TestRegistryShape:
    def test_35_metrics(self, registry: reg.MetricRegistry) -> None:
        assert len(registry) == 35
        assert len(CSV_PATH.read_text(encoding="utf-8-sig").strip().splitlines()) == 36

    def test_metric_ids_unique_and_verbatim(self, registry: reg.MetricRegistry) -> None:
        ids = [m.metric_id for m in registry]
        assert len(set(ids)) == len(ids)
        csv_ids = {row["metricId"] for row in _read_rows(CSV_PATH)}
        assert set(ids) == csv_ids
        # 不做大小写归一、不做别名：metricId 必须逐字一致
        assert all(m.metric_id == m.definition.metric_id == m.impl.metric_id for m in registry)

    def test_every_metric_has_implementation(self, registry: reg.MetricRegistry) -> None:
        for metric in registry:
            impl = metric.impl
            assert impl.kind in reg.KINDS, metric.metric_id
            assert impl.grain in reg.GRAINS, metric.metric_id
            assert impl.value_type in (reg.VALUE_LONG, reg.VALUE_DOUBLE), metric.metric_id
            assert impl.layer in (reg.LAYER_GOLD, reg.LAYER_API), metric.metric_id

    def test_no_orphan_or_private_metric(self) -> None:
        """CSV 少一行、CSV 多一行，两个方向都必须加载失败。"""

        rows = _read_rows(CSV_PATH)

        # CSV 少一行 → 代码里多出一个没人登记的指标（私造口径）
        missing = [r for r in rows if r["metricId"] != "highway.overview.total_flow"]
        path = _write_rows(CSV_PATH.parent / "_tmp_missing.csv", missing)
        try:
            with pytest.raises(reg.MetricRegistryError, match="私造口径"):
                reg.load_metric_registry(path)
        finally:
            path.unlink()

        # CSV 多一行 → 有指标没有实现（不许"少算一个也算跑完"）
        extra = list(rows) + [dict(rows[0], metricId="made.up.metric")]
        path = _write_rows(CSV_PATH.parent / "_tmp_extra.csv", extra)
        try:
            with pytest.raises(reg.MetricRegistryError, match="没有计算实现"):
                reg.load_metric_registry(path)
        finally:
            path.unlink()

    def test_threshold_lives_only_in_csv(self, tmp_path: Path) -> None:
        """阈值只能来自 CSV：改 CSV 必须生效，改代码无处可改。"""

        rows = _read_rows(CSV_PATH)
        for row in rows:
            if row["metricId"] == "highway.overview.total_flow":
                row["阈值规则"] = "abs:5"
        path = _write_rows(tmp_path / "registry.csv", rows)
        patched = reg.load_metric_registry(path)

        metric = patched.get("highway.overview.total_flow")
        assert metric.definition.tolerance_rule == "abs:5"
        # 实现（怎么算）不受阈值影响
        assert metric.impl == reg.default_metric_registry().get("highway.overview.total_flow").impl
        # 结构上也没有任何"阈值"字段可供硬编码
        names = {f.name for f in fields(reg.MetricImpl)}
        assert not any("toler" in n or "threshold" in n for n in names)

    def test_unknown_theme_rejected(self) -> None:
        assert reg.normalise_theme("lh_gold.dws_gantry_traffic_5m") == reg.THEME_GANTRY_5M
        assert reg.normalise_theme("dws_gantry_traffic_5m") == reg.THEME_GANTRY_5M
        assert reg.normalise_theme("gantry_traffic_5m") == reg.THEME_GANTRY_5M
        with pytest.raises(reg.MetricRegistryError):
            reg.normalise_theme("dws_gantry_traffic_5")


class TestThemeCoverage:
    def test_all_9_themes_have_metrics(self, registry: reg.MetricRegistry) -> None:
        assert len(reg.THEMES) == 9
        for theme in reg.THEMES:
            metrics = registry.metrics_for_theme(theme)
            assert metrics, f"{theme} 没有指标"
            assert any(m.impl.produces_rows for m in metrics), f"{theme} 没有任何可产出指标"

    def test_gold_metrics_declare_sources(self, registry: reg.MetricRegistry) -> None:
        for metric in registry.metrics_for_layer(reg.LAYER_GOLD):
            if metric.impl.produces_rows:
                assert metric.impl.source_tables, metric.metric_id
                assert metric.column, metric.metric_id

    def test_blocked_and_deprecated_do_not_produce(self, registry: reg.MetricRegistry) -> None:
        blocked = [m for m in registry if m.impl.kind == reg.KIND_BLOCKED]
        deprecated = [m for m in registry if m.impl.kind == reg.KIND_DEPRECATED]
        assert {m.metric_id for m in blocked} == {
            "service_area.customer_average_price",
            "service_area.cash_consume_ratio",
            "service_area.electronic_payment_ratio",
        }
        assert [m.metric_id for m in deprecated] == ["bigscreen.toll.yd_percentage"]
        for metric in blocked + deprecated:
            assert not metric.impl.produces_rows
            assert metric.column is None
            assert metric.metric_id not in {m.metric_id for m in registry.materialized()}

    def test_runtime_metrics_stay_out_of_gold(self, registry: reg.MetricRegistry) -> None:
        runtime = [m for m in registry if m.impl.kind == reg.KIND_RUNTIME]
        assert {m.metric_id for m in runtime} == {"export.task.rows", "api.freshness_seconds"}
        for metric in runtime:
            assert metric.impl.layer == reg.LAYER_API
            assert metric.theme is None
            assert metric.column is None
            assert not metric.impl.produces_rows

    def test_materialized_count(self, registry: reg.MetricRegistry) -> None:
        """35 = 4 不产出（3 blocked + 1 deprecated）+ 2 运行时 + 29 落表。"""

        assert len(registry.materialized()) == 29
        assert len(registry.metrics_for_layer(reg.LAYER_GOLD)) == 33


class TestTableBinding:
    def test_registry_columns_match_gold_schema(self, registry: reg.MetricRegistry) -> None:
        assert gt.binding_problems(registry) == []
        for spec in gt.GOLD_TABLES:
            columns = {m.column for m in registry.metrics_for_theme(spec.name) if m.impl.produces_rows}
            assert columns <= set(spec.metric_names())
            # 反向：表里没有"有列无指标"的孤儿列（例外列必须显式登记原因）
            extras = set(spec.metric_names()) - columns
            assert extras <= set(gt._EXTRA_METRIC_COLUMNS.get(spec.name, {}))

    def test_binding_guard_catches_wrong_column(self, registry: reg.MetricRegistry) -> None:
        broken = replace(
            registry,
            metrics=tuple(
                replace(m, impl=replace(m.impl, column="fee_amount_fen"))
                if m.metric_id == "toll.summary.received_fee"
                else m
                for m in registry
            ),
        )
        problems = gt.binding_problems(broken)
        assert any("fee_amount_fen" in p for p in problems)

    def test_binding_guard_catches_wrong_value_type(self, registry: reg.MetricRegistry) -> None:
        broken = replace(
            registry,
            metrics=tuple(
                replace(m, impl=replace(m.impl, value_type=reg.VALUE_DOUBLE))
                if m.metric_id == "traffic.rank.gantry"
                else m
                for m in registry
            ),
        )
        assert any("值类型" in p for p in gt.binding_problems(broken))

    def test_binding_guard_catches_unknown_dim(self, registry: reg.MetricRegistry) -> None:
        broken = replace(
            registry,
            metrics=tuple(
                replace(m, impl=replace(m.impl, dims=("lane_code",)))
                if m.metric_id == "traffic.rank.gantry"
                else m
                for m in registry
            ),
        )
        assert any("维度" in p for p in gt.binding_problems(broken))

    def test_binding_guard_catches_orphan_column(self, registry: reg.MetricRegistry) -> None:
        """把例外列白名单去掉，孤儿列必须报错（不能靠"反正没人看"混过去）。"""

        import lakehouse.gold.tables as tables_mod

        original = tables_mod._EXTRA_METRIC_COLUMNS
        tables_mod._EXTRA_METRIC_COLUMNS = {}
        try:
            problems = gt.binding_problems(registry)
        finally:
            tables_mod._EXTRA_METRIC_COLUMNS = original
        assert any("heavy_cnt" in p for p in problems)
        assert any("valid_cnt" in p for p in problems)


class TestSharedColumnGuard:
    def test_shared_column_must_be_same_measure(self) -> None:
        """``capture_cnt`` 被流量时序与排名共用；只改一处过滤必须当场失败。"""

        defs = reg._read_csv(CSV_PATH)  # noqa: SLF001 - 验的就是校验函数本身
        clean = tuple(reg._IMPLS)  # noqa: SLF001
        assert reg._shared_column_problems(clean) == []  # noqa: SLF001

        polluted = tuple(
            replace(impl, filter_field="vehicle_type_code", filter_values=("TRUCK",))
            if impl.metric_id == "traffic.rank.gantry"
            else impl
            for impl in clean
        )
        problems = reg._shared_column_problems(polluted)  # noqa: SLF001
        assert problems and "capture_cnt" in problems[0]

        # 完整校验也必须抛错，而不是只返回问题列表
        with pytest.raises(reg.MetricRegistryError, match="度量定义不一致"):
            reg._validate(defs, polluted)  # noqa: SLF001


class TestUnitScale:
    def test_minute_metrics_convert_seconds(self, registry: reg.MetricRegistry) -> None:
        """秒→分必须在入库前换算，否则「平均停留 600」会被读成 10 小时。"""

        for metric_id in ("service_area.avg_stay_minutes", "incident.avg_handle_minutes"):
            metric = registry.get(metric_id)
            assert metric.impl.numerator_field.endswith("_seconds")
            assert metric.impl.value_scale == pytest.approx(1 / 60)

    def test_money_metrics_do_not_scale_on_write(self, registry: reg.MetricRegistry) -> None:
        """金额入库永远是整数分：换算只发生在展示层（display_divisor）。"""

        for metric_id in (
            "highway.overview.received_fee",
            "toll.summary.received_fee",
            "toll.fee_profile.cur_month_income",
        ):
            metric = registry.get(metric_id)
            assert metric.impl.value_scale == 1.0
            assert metric.impl.value_type == reg.VALUE_LONG
        month = registry.get("toll.fee_profile.cur_month_income")
        assert month.to_display(11_500_000) == pytest.approx(11.5)  # 分 → 万元
