"""Trino 冷查询策略：窗口分档、禁止回退在线库。

每个断言都对着 02 §10.1 的一行。改路由表的人如果只改了实现没改测试，
这里会红——这正是要的效果：路由错一次，要么慢十倍，要么把在线库打穿。
"""

from __future__ import annotations

from datetime import date, timedelta

import pytest

from lakehouse.trino import policy as P

DAY = date(2026, 12, 11)


def req(days: int, **kwargs) -> P.QueryRequest:
    """跨 `days` 天的请求（`days=1` 表示同一天）。"""

    return P.QueryRequest(start=DAY, end=DAY + timedelta(days=days - 1), **kwargs)


class TestHotTier:
    def test_key_lookup_within_3_days_goes_online(self) -> None:
        decision = P.route(req(3, kind=P.QueryKind.DETAIL, match=P.MatchType.KEY))
        assert decision.engine is P.Engine.OPENGAUSS
        assert decision.sync is True
        assert decision.tier == "hot_3d"

    def test_key_lookup_beyond_3_days_leaves_online(self) -> None:
        """4 天的明细点查就不该再压在线库（在线只保 3 天）。"""

        decision = P.route(req(4, kind=P.QueryKind.DETAIL, match=P.MatchType.KEY))
        assert decision.engine is not P.Engine.OPENGAUSS


class TestFuzzyTier:
    def test_contains_within_7_days_goes_to_es(self) -> None:
        decision = P.route(req(7, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_CONTAINS))
        assert decision.engine is P.Engine.ES
        assert decision.tier == "fuzzy_7d"

    def test_contains_8_to_90_days_goes_to_starrocks_best_effort(self) -> None:
        decision = P.route(req(30, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_CONTAINS))
        assert decision.engine is P.Engine.STARROCKS
        assert "best effort" in decision.reason

    def test_contains_beyond_90_days_is_async_trino(self) -> None:
        decision = P.route(req(120, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_CONTAINS))
        assert decision.engine is P.Engine.TRINO
        assert decision.mode is P.Mode.ASYNC

    def test_contains_never_lands_on_opengauss(self) -> None:
        """02 §10.1 第 4 条：任何情况不得把包含式模糊回退到 openGauss `LIKE`。"""

        for days in (1, 3, 7, 8, 30, 90, 91, 200, 1000):
            for kind in P.QueryKind:
                decision = P.route(req(days, kind=kind, match=P.MatchType.PLATE_CONTAINS))
                assert decision.engine is not P.Engine.OPENGAUSS, (days, kind)
                P.assert_not_online_like(decision, req(days, kind=kind, match=P.MatchType.PLATE_CONTAINS))

    def test_guard_raises_if_someone_routes_contains_to_online(self) -> None:
        """守卫本身要能红：构造一个"错的路由"，断言它被拦住。"""

        bad = P.RouteDecision(P.Engine.OPENGAUSS, P.Mode.SYNC, 2, "hot_3d", "错误示范")
        with pytest.raises(P.RouteError):
            P.assert_not_online_like(
                bad, req(1, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_CONTAINS)
            )


class TestPlateTier:
    def test_exact_plate_within_90_days_goes_to_starrocks(self) -> None:
        decision = P.route(req(90, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_EXACT))
        assert decision.engine is P.Engine.STARROCKS
        assert decision.tier == "plate_90d"

    def test_prefix_beyond_90_days_is_cold(self) -> None:
        decision = P.route(req(91, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_PREFIX))
        assert decision.engine is P.Engine.TRINO


class TestDetailAndMetricTier:
    def test_detail_within_90_days_goes_to_starrocks(self) -> None:
        decision = P.route(req(90, kind=P.QueryKind.DETAIL))
        assert decision.engine is P.Engine.STARROCKS
        assert decision.tier == "detail_90d"

    def test_export_within_90_days_goes_to_starrocks(self) -> None:
        assert P.route(req(60, kind=P.QueryKind.EXPORT)).engine is P.Engine.STARROCKS

    def test_aggregate_within_13_months_reads_dws(self) -> None:
        decision = P.route(req(395, kind=P.QueryKind.AGGREGATE))
        assert decision.engine is P.Engine.STARROCKS
        assert decision.tier == "metric_13m"

    def test_detail_beyond_90_days_is_trino(self) -> None:
        decision = P.route(req(91, kind=P.QueryKind.DETAIL))
        assert decision.engine is P.Engine.TRINO
        assert decision.mode is P.Mode.ASYNC
        assert decision.timeout_s == 30


class TestColdTier:
    def test_audit_gets_longer_timeout(self) -> None:
        decision = P.route(req(200, kind=P.QueryKind.AUDIT))
        assert decision.engine is P.Engine.TRINO
        assert decision.timeout_s == P.AUDIT_TIMEOUT_S == 60

    def test_trino_unavailable_queues_instead_of_falling_back(self) -> None:
        """Trino 挂了不能把 90 天以上的扫描压到在线库：排队 + 标记降级。"""

        decision = P.route(req(200, kind=P.QueryKind.DETAIL), trino_available=False)
        assert decision.engine is P.Engine.TRINO
        assert decision.degraded is True
        assert "不回退在线库" in decision.reason

    def test_trino_is_always_async(self) -> None:
        for days in (91, 200, 1095):
            assert P.route(req(days, kind=P.QueryKind.DETAIL)).mode is P.Mode.ASYNC


class TestValidation:
    def test_reversed_range_is_rejected(self) -> None:
        with pytest.raises(P.RouteError):
            P.route(
                P.QueryRequest(start=DAY, end=DAY - timedelta(days=1), kind=P.QueryKind.DETAIL)
            )

    def test_span_over_limit_is_rejected(self) -> None:
        with pytest.raises(P.RouteError):
            P.route(req(P.MAX_SPAN_DAYS + 1, kind=P.QueryKind.DETAIL))

    def test_span_at_limit_is_allowed(self) -> None:
        assert P.route(req(P.MAX_SPAN_DAYS, kind=P.QueryKind.DETAIL)).engine is P.Engine.TRINO

    def test_page_size_limit(self) -> None:
        with pytest.raises(P.RouteError):
            P.route(
                P.QueryRequest(
                    start=DAY, end=DAY, kind=P.QueryKind.DETAIL, page_size=P.MAX_PAGE_SIZE + 1
                )
            )

    def test_page_size_must_be_positive(self) -> None:
        with pytest.raises(P.RouteError):
            P.route(P.QueryRequest(start=DAY, end=DAY, kind=P.QueryKind.DETAIL, page_size=0))


class TestTierTable:
    def test_slo_lookup(self) -> None:
        assert P.tier_slo("hot_3d") == (P.Engine.OPENGAUSS, P.Mode.SYNC, 2)
        assert P.tier_slo("cold_trino") == (P.Engine.TRINO, P.Mode.ASYNC, 30)

    def test_unknown_tier_raises(self) -> None:
        with pytest.raises(P.RouteError):
            P.tier_slo("no_such_tier")

    def test_every_tier_is_reachable(self) -> None:
        """每个档位都必须有一条真实请求能命中，否则就是死配置。"""

        hits = {
            P.route(req(1, kind=P.QueryKind.DETAIL, match=P.MatchType.KEY)).tier,
            P.route(req(5, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_CONTAINS)).tier,
            P.route(req(30, kind=P.QueryKind.DETAIL, match=P.MatchType.PLATE_EXACT)).tier,
            P.route(req(30, kind=P.QueryKind.DETAIL)).tier,
            P.route(req(200, kind=P.QueryKind.AGGREGATE)).tier,
            P.route(req(500, kind=P.QueryKind.DETAIL)).tier,
        }
        assert {name for name, *_ in P.TIERS} == hits
