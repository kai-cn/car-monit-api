"""查询路由策略：哪条查询该去哪个引擎，以及"绝对不能去哪"。

为什么策略要单独成模块、还要能被测试
--------------------------------
路由错一次不会报错，只会慢或者查出不一样的东西：
- 把包含式模糊（`%赣A%`）发给 openGauss 7，会退化成全表 `LIKE`，在线库直接被拖垮
  （02 §10.1 第 4 条明令禁止）；
- 把 90 天以上的明细发给 StarRocks，它没有那么多天的数据，返回空集，
  而空集会被当成"确实没有这条流水"——比报错更危险。

所以这里把 02 §10.1 的路由表**逐条写成代码**，并给每条规则一个可断言的结论：
`(引擎, 同步/异步, 超时, 理由)`。策略是纯函数，不碰任何客户端。

窗口分档（与 02 §10.1、04 §85 一致）
----------------------------------
| 场景 | 窗口 | 引擎 | 模式 |
|---|---|---|---|
| 主键/详情/轨迹点 | ≤ 3 d | openGauss 7 | 同步 |
| 完整车牌/前缀 | ≤ 90 d | StarRocks | 同步 |
| 包含式模糊 | ≤ 7 d | ES | 同步 |
| 包含式模糊 | 8–90 d | StarRocks（N-gram/后 4 位，best effort） | 同步 |
| 明细/聚合/导出 | ≤ 90 d | StarRocks | 同步 |
| 聚合/指标 | ≤ 13 m | StarRocks `dws_*` | 同步 |
| 明细/稽核/跨主题 | > 90 d | **Trino** | 异步（限流） |
| 任意 | > 1095 d | — | 拒绝（参数错误） |
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from enum import Enum

#: 允许的最大查询跨度（02 §10.1 第 1 步）。
MAX_SPAN_DAYS = 1095
#: 深页强制游标（同上）。
MAX_PAGE_SIZE = 100
#: Trino 并发上限（02 §10.1：Trino 要限流，不能和在线查询抢资源）。
TRINO_MAX_CONCURRENCY = 4


class Engine(str, Enum):
    OPENGAUSS = "OPENGAUSS"
    STARROCKS = "STARROCKS"
    ES = "ES"
    TRINO = "TRINO"


class Mode(str, Enum):
    SYNC = "SYNC"
    ASYNC = "ASYNC"


class MatchType(str, Enum):
    """匹配类型。包含式模糊是唯一"不能在在线库上做"的一种。"""

    KEY = "KEY"  # 主键/详情
    PLATE_EXACT = "PLATE_EXACT"  # 完整车牌
    PLATE_PREFIX = "PLATE_PREFIX"  # 车牌前缀
    PLATE_CONTAINS = "PLATE_CONTAINS"  # 包含式模糊
    NONE = "NONE"  # 聚合/指标，无匹配条件


class QueryKind(str, Enum):
    DETAIL = "DETAIL"
    AGGREGATE = "AGGREGATE"
    EXPORT = "EXPORT"
    AUDIT = "AUDIT"


class RouteError(ValueError):
    """参数不合法（不是"降级"，是拒绝执行）。"""


@dataclass(frozen=True)
class QueryRequest:
    kind: QueryKind
    start: date
    end: date
    match: MatchType = MatchType.NONE
    page_size: int = 20
    cursor: str | None = None
    cross_topic: bool = False

    @property
    def span_days(self) -> int:
        """跨度按 `[start, end)` 算：同一天是 1 天。"""

        return (self.end - self.start).days + 1


@dataclass(frozen=True)
class RouteDecision:
    engine: Engine
    mode: Mode
    timeout_s: int
    tier: str
    reason: str
    #: 是否属于"能力降级"（例如 Trino 不可用转异步），要透出到响应头。
    degraded: bool = False

    @property
    def sync(self) -> bool:
        return self.mode is Mode.SYNC


#: 分档 SLO：`(tier, 最大跨度天数, 引擎, 模式, 超时秒)`。
#: 顺序有意义：从上到下第一个匹配的档生效，所以窄窗口必须排在宽窗口前面。
TIERS: tuple[tuple[str, int, Engine, Mode, int], ...] = (
    ("hot_3d", 3, Engine.OPENGAUSS, Mode.SYNC, 2),
    ("fuzzy_7d", 7, Engine.ES, Mode.SYNC, 5),
    ("plate_90d", 90, Engine.STARROCKS, Mode.SYNC, 5),
    ("detail_90d", 90, Engine.STARROCKS, Mode.SYNC, 5),
    ("metric_13m", 395, Engine.STARROCKS, Mode.SYNC, 5),
    ("cold_trino", MAX_SPAN_DAYS, Engine.TRINO, Mode.ASYNC, 30),
)

#: 稽核类查询走 Trino 时给更长的超时（02 §10.2：稽核 60 s）。
AUDIT_TIMEOUT_S = 60


def _validate(request: QueryRequest) -> None:
    if request.end < request.start:
        raise RouteError(f"结束日 {request.end} 早于起始日 {request.start}")
    if request.span_days > MAX_SPAN_DAYS:
        raise RouteError(
            f"跨度 {request.span_days} 天超过上限 {MAX_SPAN_DAYS} 天"
        )
    if request.page_size > MAX_PAGE_SIZE:
        raise RouteError(f"pageSize {request.page_size} 超过上限 {MAX_PAGE_SIZE}")
    if request.page_size <= 0:
        raise RouteError("pageSize 必须为正数")


def route(request: QueryRequest, *, trino_available: bool = True) -> RouteDecision:
    """按 02 §10.1 决定引擎。纯函数：同一输入永远同一结论。"""

    _validate(request)
    span = request.span_days

    # 1) 包含式模糊：只有 ES（≤7d）与 StarRocks（8–90d，best effort）能接。
    #    永远不发给 openGauss —— 那是全表 LIKE，会打穿在线库（02 §10.1 第 4 条）。
    if request.match is MatchType.PLATE_CONTAINS:
        if span <= 7:
            return RouteDecision(
                Engine.ES, Mode.SYNC, 5, "fuzzy_7d", "包含式模糊 ≤7d：ES ngram"
            )
        if span <= 90:
            return RouteDecision(
                Engine.STARROCKS,
                Mode.SYNC,
                8,
                "fuzzy_90d",
                "包含式模糊 8–90d：StarRocks 后4位/前缀，best effort",
            )
        return _cold(request, trino_available, "包含式模糊 >90d 只能走 Trino")

    # 2) 主键/详情/轨迹点，3 天内：在线库点查最快
    if request.match is MatchType.KEY and span <= 3 and request.kind is QueryKind.DETAIL:
        return RouteDecision(
            Engine.OPENGAUSS, Mode.SYNC, 2, "hot_3d", "主键/详情 ≤3d：openGauss 点查"
        )

    # 3) 车牌完整值/前缀，90 天内：StarRocks 排序键前缀
    if request.match in (MatchType.PLATE_EXACT, MatchType.PLATE_PREFIX) and span <= 90:
        return RouteDecision(
            Engine.STARROCKS, Mode.SYNC, 5, "plate_90d", "车牌完整值/前缀 ≤90d：排序键前缀"
        )

    # 4) 聚合/指标，13 个月内：直接读 dws_*
    if request.kind is QueryKind.AGGREGATE and span <= 395:
        return RouteDecision(
            Engine.STARROCKS, Mode.SYNC, 5, "metric_13m", "聚合 ≤13m：StarRocks dws_*"
        )

    # 5) 明细/导出，90 天内：StarRocks
    if span <= 90 and request.kind in (QueryKind.DETAIL, QueryKind.EXPORT):
        return RouteDecision(
            Engine.STARROCKS, Mode.SYNC, 5, "detail_90d", "明细/导出 ≤90d：StarRocks"
        )

    # 6) 其余（>90d 明细、跨主题、稽核）→ Trino 异步
    return _cold(request, trino_available, "明细/稽核 >90d 或跨主题")


def _cold(request: QueryRequest, trino_available: bool, reason: str) -> RouteDecision:
    """冷查询：Trino 一律异步（02 §10.2：非交互，10–30 s）。

    Trino 不可用时**不**降级到在线库：宁可返回 503 / 让任务排队，也不把
    90 天以上的扫描压到 openGauss 上。`degraded=True` 让调用方知道
    "这次慢是因为冷引擎不可用"，而不是"数据量突然变大"。
    """

    timeout = AUDIT_TIMEOUT_S if request.kind is QueryKind.AUDIT else 30
    if not trino_available:
        return RouteDecision(
            Engine.TRINO,
            Mode.ASYNC,
            timeout,
            "cold_trino",
            f"{reason}；Trino 不可用 → 任务排队，不回退在线库",
            degraded=True,
        )
    return RouteDecision(Engine.TRINO, Mode.ASYNC, timeout, "cold_trino", reason)


def assert_not_online_like(decision: RouteDecision, request: QueryRequest) -> None:
    """守卫：包含式模糊绝不能落到 openGauss。

    这条规则在 `route` 里已经成立，但路由将来可能被改（加档位、加引擎）。
    把"禁止"写成独立断言，测试就能直接钉住它，而不必反推路由表。
    """

    if request.match is MatchType.PLATE_CONTAINS and decision.engine is Engine.OPENGAUSS:
        raise RouteError(
            "包含式模糊禁止路由到 openGauss 7：会退化成全表 LIKE，打穿在线库"
        )


def tier_slo(tier: str) -> tuple[Engine, Mode, int]:
    """档位 → `(引擎, 模式, 超时秒)`；未知档位直接报错（不许静默兜底）。"""

    for name, _days, engine, mode, timeout in TIERS:
        if name == tier:
            return engine, mode, timeout
    raise RouteError(f"未知档位 {tier!r}")


__all__ = [
    "AUDIT_TIMEOUT_S",
    "Engine",
    "MAX_PAGE_SIZE",
    "MAX_SPAN_DAYS",
    "MatchType",
    "Mode",
    "QueryKind",
    "QueryRequest",
    "RouteDecision",
    "RouteError",
    "TIERS",
    "TRINO_MAX_CONCURRENCY",
    "assert_not_online_like",
    "route",
    "tier_slo",
]
