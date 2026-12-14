"""湖仓业务查询 API（``lakehouse-api.yaml`` 的 14 个业务/元数据接口）。

已实现的 14 条
--------------
======================  ==========================================
抓拍 ``/captures``       列表（6 类事件合并）+ 详情
轨迹 ``/trajectories``   列表 + 详情（含抽稀与 polyline 编码）
指标 ``/metrics``        traffic / toll / vehicles / catalog
字典 ``/dictionaries``   7 类，静态表 + 维表派生
媒体 ``/media``          签名 URL + 缩略图 URL
元数据 ``/meta``         新鲜度 + 质量报告
管理 ``/admin/recompute`` 重算受理（只入队，不同步跑）
======================  ==========================================

刻意没做的三件事
----------------
1. **不返回明文车牌**。``includePlainPlate`` 需要 ``plate:plain`` 权限并写审计，
   当前没有调用方身份与审计表接线，所以一律 403 并说明原因——比返回一个
   "看起来能用"的字段安全。
2. **不做跨源 join 取设施名**。``facilityName`` 留空。维表是 SCD2，
   按 event_time 找当时的版本才对，随手 join 当前版本会给出错误的历史名称。
3. **不在 API 里跑重算**。``/admin/recompute`` 只生成任务并返回 202，
   真跑由调度器执行（与 ``cli gold`` 共用一条路径），避免一个 HTTP 请求
   卡住十分钟还把超时算成失败。
"""

from __future__ import annotations

import functools
import math
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Mapping, Sequence

from fastapi import APIRouter, Body, Depends, Query, Request
from fastapi.responses import JSONResponse

from ..gold import registry as gold_reg
from ..gold import tables as gold_tables
from ..logging import get_logger
from .envelope import (
    EnvelopeBuilder,
    Window,
    ApiError,
    bad_request,
    decode_cursor,
    error_response,
    forbidden,
    new_request_id,
    not_found,
    require_window,
    source_label,
    unavailable,
)
from .source import (
    GOLD_NS,
    SILVER_NS,
    IcebergSource,
    TableRef,
    alive_filter,
    apply_cursor,
    business_date_in,
    page,
    sort_rows,
    time_range,
)

log = get_logger("lakehouse.query.router")

# ---------------------------------------------------------------------------
# 事件类型 → Silver 表
# ---------------------------------------------------------------------------
#: 契约的 eventType 到物理表的映射。6 类事件在 Silver 里是 6 张表（不是一个
#: 统一大表），所以列表接口必须合并后排序——这也是分页要用 keyset 的原因：
#: 合并结果的 offset 无法下推给任何一张表。
CAPTURE_TABLES: dict[str, str] = {
    "GANTRY_PASS": "dwd_gantry_capture",
    "STATION_PASS": "dwd_station_capture",
    "BOUNDARY_PASS": "dwd_boundary_capture",
    "SERVICE_AREA_PASS": "dwd_service_area_capture",
    "WEIGH_PASS": "dwd_weigh_event",
    "TOLL_TRANSACTION": "dwd_toll_transaction",
}

#: 合并后统一输出的字段（缺的填 None）。
CAPTURE_FIELDS: tuple[str, ...] = (
    "event_id",
    "event_type",
    "event_time",
    "business_date",
    "plate_masked",
    "plate_color_code",
    "vehicle_type_code",
    "facility_id",
    "facility_code",
    "road_code",
    "section_code",
    "org_code",
    "travel_direction",
    "passage_direction",
    "longitude",
    "latitude",
    "speed_kph",
    "media_id",
    "quality_flags",
    "fee_amount_fen",
    "weight_kg",
)

#: 每张表实际存在的列（用于 selected_fields，避免"选了不存在的列"直接抛错）。
_TABLE_COLUMNS: dict[str, tuple[str, ...]] = {}


def _columns_of(src: IcebergSource, table: str) -> tuple[str, ...]:
    if table not in _TABLE_COLUMNS:
        ref = TableRef(SILVER_NS, table)
        try:
            schema = src.require(ref).schema()
            _TABLE_COLUMNS[table] = tuple(field.name for field in schema.fields)
        except ApiError:
            raise
    return _TABLE_COLUMNS[table]


def _project(table: str, src: IcebergSource) -> tuple[str, ...]:
    have = set(_columns_of(src, table))
    return tuple(name for name in CAPTURE_FIELDS if name in have)


# ---------------------------------------------------------------------------
# 指标 → Gold 表
# ---------------------------------------------------------------------------
#: (指标名, 请求粒度) → (Gold 表, 表自带粒度)。
#: 请求比表更细 → 400（合成不出来）；更粗 → 内存聚合，并置 ``granularityAdjusted``。
TRAFFIC_METRICS: dict[str, tuple[str, str]] = {
    "gantry_flow": ("dws_gantry_traffic_5m", "5m"),
    "station_flow": ("dws_station_traffic_5m", "5m"),
    "section_flow": ("dws_section_traffic_1h", "1h"),
    "boundary_flow": ("dws_boundary_traffic_1d", "1d"),
    "service_area_flow": ("dws_service_area_traffic_1h", "1h"),
}

_GRANULARITY_MINUTES = {"5m": 5, "1h": 60, "1d": 1440}

#: 各交通指标的维度列与计数列。
TRAFFIC_SHAPE: dict[str, tuple[str, tuple[str, ...], tuple[str, ...]]] = {
    "gantry_flow": ("gantry_id", ("gantry_id", "travel_direction"), ("capture_cnt", "total_flow_cnt", "heavy_cnt")),
    "station_flow": ("station_id", ("station_id", "passage_direction"), ("capture_cnt",)),
    "section_flow": ("section_code", ("section_code", "travel_direction"), ("capture_cnt",)),
    "boundary_flow": ("boundary_id", ("boundary_id",), ("capture_cnt", "distinct_vehicle_cnt")),
    "service_area_flow": ("service_area_id", ("service_area_id",), ("on_site_cnt",)),
}

#: 全省汇总行的哨兵维度（Gold 用 ``*`` 表示"不按维度拆"）。
ALL_SCOPE = "*"


# ---------------------------------------------------------------------------
# 字典
# ---------------------------------------------------------------------------
PLATE_COLORS = [
    (0, "蓝"),
    (1, "黄"),
    (2, "黑"),
    (3, "白"),
    (4, "绿"),
    (5, "黄绿"),
    (6, "其他"),
]

VEHICLE_TYPES = [
    ("CAR", "客车"),
    ("TRUCK", "货车"),
    ("BUS", "大中巴"),
    ("OTHER", "其他"),
]

DIRECTIONS = [("UP", "上行"), ("DOWN", "下行"), ("UNKNOWN", "未知")]

EVENT_TYPES = [(k, k) for k in CAPTURE_TABLES]

QUALITY_FLAGS = [
    ("OK", "正常"),
    ("APPROX", "近似"),
    ("LOW_CONFIDENCE", "低置信"),
    ("BASELINE_MISSING", "基线缺失"),
    ("COORD_INVALID", "坐标非法"),
    ("PLATE_INVALID", "车牌非法"),
]


# ---------------------------------------------------------------------------
# 工具
# ---------------------------------------------------------------------------
def _iso(value: Any) -> str | None:
    if value is None:
        return None
    if isinstance(value, datetime):
        if value.tzinfo is None:
            value = value.replace(tzinfo=timezone.utc)
        return value.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
    if isinstance(value, date):
        return value.isoformat()
    return str(value)


def _to_capture(row: Mapping[str, Any]) -> dict[str, Any]:
    """Silver 行 → 契约 ``CaptureEvent``。字段名逐字对齐契约，不多不少。"""

    return {
        "eventId": row.get("event_id"),
        "eventType": row.get("event_type"),
        "eventTime": _iso(row.get("event_time")),
        "businessDate": _iso(row.get("business_date")),
        "plateMasked": row.get("plate_masked"),
        "platePlain": None,
        "plateColorCode": row.get("plate_color_code"),
        "vehicleTypeCode": row.get("vehicle_type_code"),
        "facilityId": row.get("facility_id"),
        "facilityCode": row.get("facility_code"),
        "facilityName": None,
        "roadCode": row.get("road_code"),
        "sectionCode": row.get("section_code"),
        "orgCode": row.get("org_code"),
        "travelDirection": row.get("travel_direction"),
        "passageDirection": row.get("passage_direction"),
        "longitude": _float(row.get("longitude")),
        "latitude": _float(row.get("latitude")),
        "speedKph": _float(row.get("speed_kph")),
        "feeAmountFen": row.get("fee_amount_fen"),
        "weightKg": row.get("weight_kg"),
        "mediaId": row.get("media_id"),
        "qualityFlags": list(row.get("quality_flags") or []),
    }


def _float(value: Any) -> float | None:
    if value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def _plate_matches(pattern: str, value: str | None) -> bool:
    """``*`` 通配，大小写不敏感。

    车牌脱敏后形如 ``赣A***12``，所以"查某车"实际是按脱敏串匹配；
    真要精确定位得用 ``plateKey``，那需要 HMAC 密钥，不在查询服务里做。
    """

    if value is None:
        return False
    if "*" not in pattern:
        return pattern.upper() == value.upper()
    head, _, tail = pattern.partition("*")
    value = value.upper()
    return value.startswith(head.upper()) and value.endswith(tail.upper())


def _wrap(fn: Callable[..., Any]) -> Callable[..., Any]:
    """把 ``ApiError`` 转成契约错误体。

    FastAPI 默认把 HTTPException 渲染成 ``{"detail": ...}``，与契约的
    ``code/message/requestId`` 不符。挂在路由上而不是全局 handler 上，
    是因为全局 handler 会连运维接口一起改掉——那些接口已有调用方。
    """

    @functools.wraps(fn)
    def inner(*args: Any, **kwargs: Any) -> Any:
        try:
            return fn(*args, **kwargs)
        except ApiError as exc:
            return error_response(exc, new_request_id())

    return inner


def _ok(data: Any, *, request_id: str, **meta: Any) -> dict[str, Any]:
    return EnvelopeBuilder.build(data, request_id=request_id, **meta)


# ---------------------------------------------------------------------------
# 路由
# ---------------------------------------------------------------------------
def create_query_router(
    ctx: Any,
    *,
    require_token: Callable[..., Any] | None = None,
    trino_available: bool = False,
    recompute_queue: Callable[[dict[str, Any]], dict[str, Any]] | None = None,
) -> APIRouter:
    """构造查询路由。

    ``ctx`` 只用到 ``catalog`` 与 ``cfg``，与 ``ServiceContext`` 解耦，
    测试可以直接塞一个轻量对象。
    """

    src = IcebergSource(ctx.catalog)
    router = APIRouter(prefix="/api/v1/lake", tags=["query"])
    deps = [Depends(require_token)] if require_token else []
    # 当前所有业务路由都通过 IcebergSource 直扫；Trino 只是部署可用性开关，
    # 并未接入本路由的 SQL 执行。因此不能把 trino_available 当成真实数据来源。
    source, degraded, reason = source_label(trino=False)

    # -- 抓拍 ---------------------------------------------------------
    def list_captures(
        startTime: str = Query(..., alias="startTime"),
        endTime: str = Query(..., alias="endTime"),
        eventType: str | None = None,
        plate: str | None = Query(default=None, max_length=16),
        plateColor: int | None = Query(default=None, ge=0, le=9),
        vehicleType: str | None = None,
        facilityId: str | None = Query(default=None, max_length=64),
        roadCode: str | None = Query(default=None, max_length=32),
        sectionCode: str | None = Query(default=None, max_length=64),
        orgCode: str | None = Query(default=None, max_length=32),
        direction: str | None = None,
        minFeeFen: int | None = Query(default=None, ge=0),
        maxFeeFen: int | None = Query(default=None, ge=0),
        hasMedia: bool | None = None,
        qualityFlag: str | None = Query(default=None, max_length=32),
        pageSize: int = Query(default=50, ge=1, le=200),
        cursor: str | None = None,
        sort: str = "eventTime:desc",
        withTotal: bool = False,
        includePlainPlate: bool = False,
    ) -> Any:
        if includePlainPlate:
            raise forbidden("includePlainPlate 需要 plate:plain 权限并写审计；当前未接线，一律拒绝")

        window = require_window(startTime, endTime, kind="captures")
        if eventType and eventType not in CAPTURE_TABLES:
            raise bad_request(f"eventType 不支持：{eventType}")
        if sort not in {"eventTime:desc", "eventTime:asc", "feeAmountFen:desc"}:
            raise bad_request(f"sort 不支持：{sort}")

        keys: list[tuple[str, bool]] = (
            [("event_time", True), ("event_id", True)]
            if sort == "eventTime:desc"
            else [("event_time", False), ("event_id", False)]
            if sort == "eventTime:asc"
            else [("fee_amount_fen", True), ("event_id", True)]
        )

        wanted = [eventType] if eventType else list(CAPTURE_TABLES)
        rows: list[dict[str, Any]] = []
        # 六类事件合并查询共享一个物化预算，避免每张表各自 100k 导致
        # 单个请求累计把数十万/百万行全部搬进 API 进程。
        max_capture_rows = 100_000
        available = 0
        for kind in wanted:
            table = CAPTURE_TABLES[kind]
            ref = TableRef(SILVER_NS, table)
            if not src.has_table(ref):
                # 单类事件表缺失：如果用户点名要这一类，就是"没得查"；否则跳过
                if eventType:
                    raise unavailable(f"{ref.identifier} 尚未产出，{kind} 暂无数据")
                continue
            available += 1
            filters = [time_range("event_time", window.start, window.end)]
            bd = business_date_in(window.business_dates())
            if bd is not None:
                filters.append(bd)
            for column, value in (
                ("facility_id", facilityId),
                ("road_code", roadCode),
                ("section_code", sectionCode),
                ("org_code", orgCode),
                ("travel_direction", direction),
                ("vehicle_type_code", vehicleType),
                ("plate_color_code", plateColor),
            ):
                if value is not None:
                    from pyiceberg.expressions import EqualTo

                    filters.append(EqualTo(column, value))
            # 表存在但扫描失败属于数据源故障，必须整体失败；不能跳过单表后
            # 把不完整结果伪装成成功响应。表不存在已在 has_table 分支单独处理。
            chunk = src.rows(
                ref,
                row_filter=alive_filter(*filters),
                columns=_project(table, src),
                max_rows=max_capture_rows - len(rows),
            )
            rows.extend(chunk)

        if available == 0:
            # 一张抓拍表都没有：这是"没得查"，不是"今天没车"。
            # 返回 200 + [] 会让前端画一个空列表，而真正的原因是物化从没跑过。
            raise unavailable(
                "lh_silver 下没有任何抓拍表（dwd_gantry_capture 等均不存在）；"
                "请先跑 Silver 物化"
            )

        # 通配车牌、媒体有无、费用区间、质量标记：这些没法下推，只能内存过滤
        if plate:
            rows = [r for r in rows if _plate_matches(plate, r.get("plate_masked"))]
        if hasMedia is not None:
            rows = [r for r in rows if (r.get("media_id") is not None) == hasMedia]
        if minFeeFen is not None:
            rows = [r for r in rows if (r.get("fee_amount_fen") or 0) >= minFeeFen]
        if maxFeeFen is not None:
            rows = [r for r in rows if r.get("fee_amount_fen") is not None and r["fee_amount_fen"] <= maxFeeFen]
        if qualityFlag:
            rows = [r for r in rows if qualityFlag in (r.get("quality_flags") or [])]

        ordered = sort_rows(rows, keys)
        if cursor:
            ordered = apply_cursor(ordered, decode_cursor(cursor, expected=len(keys)), keys)
        items, next_cursor = page(ordered, size=pageSize, keys=keys)

        return _ok(
            [_to_capture(r) for r in items],
            request_id=new_request_id(),
            source=source,
            degraded=degraded,
            degrade_reason=reason,
            total=len(rows) if withTotal else None,
            next_cursor=next_cursor,
            freshness_seconds=_freshness_seconds(window.end),
        )

    router.get("/captures", dependencies=deps)(_wrap(list_captures))

    def get_capture(eventId: str) -> Any:
        from pyiceberg.expressions import EqualTo

        for kind, table in CAPTURE_TABLES.items():
            ref = TableRef(SILVER_NS, table)
            if not src.has_table(ref):
                continue
            found = src.rows(ref, row_filter=alive_filter(EqualTo("event_id", eventId)))
            if found:
                return _ok(_to_capture(found[0]), request_id=new_request_id(), source=source)
        raise not_found(f"抓拍事件不存在：{eventId}")

    router.get("/captures/{eventId}", dependencies=deps)(_wrap(get_capture))

    # -- 轨迹 ---------------------------------------------------------
    TRAJ = TableRef(SILVER_NS, "dwd_vehicle_trajectory")
    POINT = TableRef(SILVER_NS, "dwd_trajectory_point")

    def list_trajectories(
        startTime: str = Query(..., alias="startTime"),
        endTime: str = Query(..., alias="endTime"),
        plate: str = Query(..., max_length=16),
        orgCode: str | None = Query(default=None, max_length=32),
        completionStatus: str | None = None,
        routeScope: str | None = None,
        pageSize: int = Query(default=50, ge=1, le=200),
        cursor: str | None = None,
    ) -> Any:
        window = require_window(startTime, endTime, kind="trajectories")
        from pyiceberg.expressions import EqualTo

        filters: list[Any] = [time_range("enter_time", window.start, window.end)]
        bd = business_date_in(window.business_dates())
        if bd is not None:
            filters.append(bd)
        if completionStatus:
            filters.append(EqualTo("completion_status", completionStatus))
        if routeScope:
            filters.append(EqualTo("route_scope", routeScope))
        if orgCode:
            filters.append(EqualTo("org_code", orgCode))

        rows = src.rows(TRAJ, row_filter=alive_filter(*filters))
        rows = [r for r in rows if _plate_matches(plate, r.get("plate_masked"))]

        keys = [("enter_time", True), ("cid", True)]
        ordered = sort_rows(rows, keys)
        if cursor:
            ordered = apply_cursor(ordered, decode_cursor(cursor, expected=2), keys)
        items, next_cursor = page(ordered, size=pageSize, keys=keys)
        return _ok(
            [_to_traj_summary(r) for r in items],
            request_id=new_request_id(),
            source=source,
            degraded=degraded,
            degrade_reason=reason,
            next_cursor=next_cursor,
        )

    router.get("/trajectories", dependencies=deps)(_wrap(list_trajectories))

    def get_trajectory(
        cid: str,
        includePoints: bool = True,
        maxPoints: int = Query(default=2000, ge=1, le=10000),
        simplify: bool = False,
        format: str = "json",
    ) -> Any:
        if format not in {"json", "polyline"}:
            raise bad_request(f"format 不支持：{format}")
        from pyiceberg.expressions import EqualTo

        head = src.rows(TRAJ, row_filter=alive_filter(EqualTo("cid", cid)))
        if not head:
            raise not_found(f"轨迹不存在：{cid}")
        summary = _to_traj_summary(head[0])
        payload: dict[str, Any] = dict(summary)
        payload["truncated"] = False
        payload["points"] = []

        if includePoints:
            points = src.rows(POINT, row_filter=alive_filter(EqualTo("cid", cid)))
            points.sort(key=lambda r: r.get("point_time") or datetime.min.replace(tzinfo=timezone.utc))
            total = len(points)
            if total > maxPoints:
                points = _downsample(points, maxPoints)
                payload["truncated"] = True
            if simplify:
                points = _simplify(points)
            if format == "polyline":
                payload["polyline"] = _encode_polyline(points)
            payload["points"] = [
                {
                    "t": _iso(p.get("point_time") or p.get("event_time")),
                    "lon": _float(p.get("lon") if p.get("lon") is not None else p.get("longitude")),
                    "lat": _float(p.get("lat") if p.get("lat") is not None else p.get("latitude")),
                    "type": p.get("point_type"),
                    "facilityId": p.get("facility_id"),
                    "speedKph": _float(p.get("speed_kph")),
                }
                for p in points
            ]
        return _ok(payload, request_id=new_request_id(), source=source, degraded=degraded, degrade_reason=reason)

    router.get("/trajectories/{cid}", dependencies=deps)(_wrap(get_trajectory))

    # -- 指标 ---------------------------------------------------------
    def get_traffic_metrics(
        metric: str,
        startTime: str = Query(..., alias="startTime"),
        endTime: str = Query(..., alias="endTime"),
        granularity: str = "5m",
        dimType: str | None = None,
        dimIds: str | None = None,
        orgCode: str | None = None,
        direction: str | None = None,
        topN: int = Query(default=20, ge=1, le=100),
    ) -> Any:
        if metric not in TRAFFIC_METRICS:
            raise bad_request(f"metric 不支持：{metric}")
        if granularity not in _GRANULARITY_MINUTES:
            raise bad_request(f"granularity 不支持：{granularity}")
        table, natural = TRAFFIC_METRICS[metric]
        if _GRANULARITY_MINUTES[granularity] < _GRANULARITY_MINUTES[natural]:
            raise bad_request(
                f"{metric} 最细只到 {natural}，无法合成 {granularity}；请改用导出接口自行降采样"
            )
        window = require_window(startTime, endTime, kind="metrics")
        dim_key, dim_columns, value_columns = TRAFFIC_SHAPE[metric]

        rows = _gold_rows(src, table, window, extra_filters=())
        if orgCode:
            rows = [r for r in rows if r.get("org_code") == orgCode]
        if direction:
            rows = [r for r in rows if r.get("travel_direction") == direction]
        if dimIds:
            wanted = {x for x in dimIds.split(",") if x}
            rows = [r for r in rows if r.get(dim_key) in wanted]

        adjusted = granularity != natural
        series = _series_from_gold(
            rows,
            dim_columns=dim_columns,
            value_columns=value_columns,
            granularity=granularity,
            adjusted=adjusted,
        )
        series.sort(key=lambda s: s["dimId"] == ALL_SCOPE)  # 明细在前，全省汇总在后
        return _ok(
            {
                "metric": metric,
                "granularity": granularity,
                "series": series[:topN] if topN else series,
            },
            request_id=new_request_id(),
            source=source,
            degraded=degraded,
            degrade_reason=reason,
            granularity_adjusted=adjusted,
        )

    router.get("/metrics/traffic", dependencies=deps)(_wrap(get_traffic_metrics))

    def get_toll_metrics(
        metric: str,
        startTime: str = Query(..., alias="startTime"),
        endTime: str = Query(..., alias="endTime"),
        granularity: str = "1d",
        orgCode: str | None = None,
    ) -> Any:
        value_by_metric = {
            "toll_fee": "fee_fen",
            "toll_transaction": "transaction_cnt",
            "etc_ratio": "car_truck_ratio",
            "reversal": "month_ratio_pct",
        }
        if metric not in value_by_metric:
            raise bad_request(f"metric 不支持：{metric}")
        if granularity not in {"1h", "1d"}:
            raise bad_request(f"granularity 不支持：{granularity}")
        if granularity == "1h":
            raise bad_request("dws_toll_fee_1d 只有日粒度，1h 需先补 1h 表（见交接文档 OPEN-3）")

        window = require_window(startTime, endTime, kind="metrics")
        rows = _gold_rows(src, "dws_toll_fee_1d", window)
        if orgCode:
            rows = [r for r in rows if r.get("org_code") == orgCode]
        series = _series_from_gold(
            rows,
            dim_columns=("station_id", "org_code"),
            value_columns=(value_by_metric[metric],),
            granularity=granularity,
            adjusted=False,
        )
        series.sort(key=lambda s: s["dimId"] == ALL_SCOPE)
        return _ok(
            {"metric": metric, "granularity": granularity, "series": series},
            request_id=new_request_id(),
            source=source,
            degraded=degraded,
            degrade_reason=reason,
            currency="CNY" if metric == "toll_fee" else None,
        )

    router.get("/metrics/toll", dependencies=deps)(_wrap(get_toll_metrics))

    def get_vehicle_metrics(
        metric: str,
        startTime: str = Query(..., alias="startTime"),
        endTime: str = Query(..., alias="endTime"),
        granularity: str = "1d",
        dimType: str | None = None,
    ) -> Any:
        value_by_metric = {
            "trip_count": "distinct_vehicle_cnt",
            "completion_rate": "complete_rate",
        }
        if metric not in value_by_metric:
            raise bad_request(
                f"metric 不支持：{metric}（cross_province_rate / avg_duration 依赖轨迹作业产出，见 OPEN-4）"
            )
        window = require_window(startTime, endTime, kind="metrics")
        rows = _gold_rows(src, "dws_trajectory_1d", window)
        dims = ("vehicle_type_code",) if dimType == "vehicle_type" else ("org_code",)
        series = _series_from_gold(
            rows,
            dim_columns=dims,
            value_columns=(value_by_metric[metric],),
            granularity=granularity,
            adjusted=False,
        )
        return _ok(
            {"metric": metric, "granularity": granularity, "series": series},
            request_id=new_request_id(),
            source=source,
            degraded=degraded,
            degrade_reason=reason,
        )

    router.get("/metrics/vehicles", dependencies=deps)(_wrap(get_vehicle_metrics))

    def get_metric_catalog() -> Any:
        items = []
        for theme in gold_reg.THEMES:
            for metric in gold_reg.metrics_for_theme(theme):
                impl = metric.impl
                items.append(
                    {
                        "metricId": metric.metric_id,
                        "name": getattr(metric, "name", metric.metric_id),
                        "theme": theme,
                        "unit": getattr(metric, "unit", None),
                        "kind": impl.kind,
                        "sourceTables": list(impl.source_tables),
                        "available": impl.kind not in {"blocked", "deprecated"},
                    }
                )
        return _ok(items, request_id=new_request_id(), source="CACHE")

    router.get("/metrics/catalog", dependencies=deps)(_wrap(get_metric_catalog))

    # -- 字典 ---------------------------------------------------------
    def get_dictionary(type: str) -> Any:
        mapping = {
            "plate_color": [{"code": str(c), "name": n} for c, n in PLATE_COLORS],
            "vehicle_type": [{"code": c, "name": n} for c, n in VEHICLE_TYPES],
            "direction": [{"code": c, "name": n} for c, n in DIRECTIONS],
            "event_type": [{"code": c, "name": n} for c, n in EVENT_TYPES],
            "quality_flag": [{"code": c, "name": n} for c, n in QUALITY_FLAGS],
        }
        if type in mapping:
            return _ok(mapping[type], request_id=new_request_id(), source="CACHE")
        if type in {"org", "road"}:
            dim = "dim_road" if type == "road" else "dim_device"
            rows = _dim_current(src, dim)
            key = "road_code" if type == "road" else "device_id"
            name = "road_name" if type == "road" else "device_name"
            return _ok(
                [{"code": r.get(key), "name": r.get(name) or r.get(key)} for r in rows],
                request_id=new_request_id(),
                source=source,
                degraded=degraded,
                degrade_reason=reason,
            )
        raise bad_request(f"字典类型不支持：{type}")

    router.get("/dictionaries/{type}", dependencies=deps)(_wrap(get_dictionary))

    # -- 媒体 ---------------------------------------------------------
    def _media(mediaId: str, purpose: str) -> Any:
        """签发一次签名 URL。

        三步缺一不可：目录查对象键 → 存储签名 → 校验状态。
        **不能跳过目录去拼键**：键里有日期分区，只凭 mediaId 拼不出来。
        """

        catalog = getattr(ctx, "media_catalog", None)
        if catalog is None:
            raise unavailable("图片目录未接线（LAKEHOUSE_CTL_DSN），无法定位对象键")
        try:
            record = catalog.lookup(mediaId)
        except Exception as exc:  # noqa: BLE001 - 目录实现可能抛 MediaCatalogError
            # 目录查不了（DB 挂了 / 表不存在）是**不可用**，不是内部错误。
            # 不接这一层的话会冒成 500：调用方看到 500 会以为是自己请求的问题，
            # 而 503 才是"稍后重试"的正确信号，也不会把栈打到响应里。
            raise unavailable(f"图片目录不可用：{exc}") from exc
        if record is None:
            raise not_found(f"图片不存在：{mediaId}")
        if not record.available:
            raise ApiError(
                410,
                "GONE",
                f"图片状态为 {record.status}，不可访问（生命周期已转冷或已删除）",
            )

        store = getattr(ctx, "media_store", None)
        if store is None:
            raise unavailable("媒体存储未配置（LAKEHOUSE_MEDIA_*），无法签发 URL")

        from ..media import policy

        ttl = policy.ttl_for(purpose)
        expires = datetime.now(timezone.utc) + timedelta(seconds=ttl)
        try:
            # 不允许因旧签名接口缺少 ttl 参数而回退到存储 SDK 默认有效期。
            url = store.presign(record.object_key, ttl)
        except Exception as exc:  # noqa: BLE001
            raise unavailable(f"签名失败：{exc}") from exc

        return _ok(
            {
                "mediaId": mediaId,
                "url": url,
                "expiresAt": _iso(expires),
                "contentType": record.content_type,
                "kind": "thumbnail" if purpose == "thumbnail" else "capture",
            },
            request_id=new_request_id(),
            source="OBS",
        )

    def get_media_url(mediaId: str) -> Any:
        return _media(mediaId, "detail")

    router.get("/media/{mediaId}/url", dependencies=deps)(_wrap(get_media_url))

    def get_media_thumbnail(mediaId: str) -> Any:
        return _media(mediaId, "thumbnail")

    router.get("/media/{mediaId}/thumbnail", dependencies=deps)(_wrap(get_media_thumbnail))

    # -- 元数据 -------------------------------------------------------
    def get_freshness() -> Any:
        items = []
        for table in [*CAPTURE_TABLES.values(), "dwd_vehicle_trajectory", "dwd_trajectory_point"]:
            ref = TableRef(SILVER_NS, table)
            items.append(_freshness_of(src, ref))
        for spec in gold_tables.GOLD_TABLES:
            items.append(_freshness_of(src, TableRef(GOLD_NS, spec.name)))
        return _ok(items, request_id=new_request_id(), source=source, degraded=degraded, degrade_reason=reason)

    router.get("/meta/freshness", dependencies=deps)(_wrap(get_freshness))

    def get_quality(date: str, dataset: str | None = None) -> Any:
        try:
            day = date_cls.fromisoformat(date)
        except ValueError:
            raise bad_request(f"date 不是合法日期：{date!r}") from None
        items = []
        targets = [dataset] if dataset else [*CAPTURE_TABLES.values()]
        for table in targets:
            ref = TableRef(SILVER_NS, table)
            if not src.has_table(ref):
                continue
            items.append(_quality_of(src, ref, day))
        return _ok(items, request_id=new_request_id(), source=source, degraded=degraded, degrade_reason=reason)

    router.get("/meta/quality", dependencies=deps)(_wrap(get_quality))

    # -- 重算 ---------------------------------------------------------
    def create_recompute(payload: dict[str, Any] = Body(...)) -> Any:
        if recompute_queue is None:
            raise unavailable("重算队列未配置：本实例是只读查询节点")
        day = payload.get("date") or payload.get("businessDate")
        if not day:
            raise bad_request("缺少 date")
        try:
            date_cls.fromisoformat(str(day))
        except ValueError:
            raise bad_request(f"date 不是合法日期：{day!r}") from None
        job = recompute_queue(payload)
        return JSONResponse(
            status_code=202,
            content=_ok(job, request_id=new_request_id(), source="CACHE"),
        )

    router.post("/admin/recompute", dependencies=deps)(_wrap(create_recompute))

    return router


# ---------------------------------------------------------------------------
# 实现细节
# ---------------------------------------------------------------------------
date_cls = date


def _freshness_seconds(reference: datetime) -> int:
    return max(0, int((datetime.now(timezone.utc) - reference).total_seconds()))


def _freshness_of(src: IcebergSource, ref: TableRef) -> dict[str, Any]:
    # 只有明确的 NoSuchTable 才是 MISSING；Catalog/网络故障必须向上抛 503，
    # 不能把基础设施不可用伪装成某张数据集尚未产出。
    if not src.has_table(ref):
        return {
            "dataset": ref.identifier,
            "status": "MISSING",
            "lastCommitAt": None,
            "freshnessSeconds": None,
            "reason": "表不存在或尚未物化",
        }
    table = src.require(ref)
    snapshot = table.current_snapshot()
    if snapshot is None:
        return {
            "dataset": ref.identifier,
            "status": "EMPTY",
            "lastCommitAt": None,
            "freshnessSeconds": None,
            "reason": "表已建但还没有快照",
        }
    at = datetime.fromtimestamp(snapshot.timestamp_ms / 1000, tz=timezone.utc)
    return {
        "dataset": ref.identifier,
        "status": "OK",
        "lastCommitAt": _iso(at),
        "freshnessSeconds": _freshness_seconds(at),
        "reason": None,
    }


def _quality_of(src: IcebergSource, ref: TableRef, day: date) -> dict[str, Any]:
    from pyiceberg.expressions import EqualTo

    rows = src.rows(ref, row_filter=alive_filter(EqualTo("business_date", day)))
    total = len(rows)
    flagged = sum(1 for r in rows if r.get("quality_flags"))
    deleted = sum(1 for r in rows if r.get("is_deleted"))
    return {
        "dataset": ref.identifier,
        "date": day.isoformat(),
        "rows": total,
        "flaggedRows": flagged,
        "flaggedRatio": round(flagged / total, 4) if total else None,
        "tombstonedRows": deleted,
        "status": "OK" if total else "EMPTY",
    }


def _gold_rows(
    src: IcebergSource,
    table: str,
    window: Window,
    *,
    extra_filters: Sequence[Any] = (),
) -> list[dict[str, Any]]:
    ref = TableRef(GOLD_NS, table)
    filters: list[Any] = [time_range("window_start", window.start, window.end)]
    bd = business_date_in(window.business_dates())
    if bd is not None:
        filters.append(bd)
    filters.extend(extra_filters)
    from pyiceberg.expressions import And

    return src.rows(ref, row_filter=And(*filters))


def _bucket(value: datetime, granularity: str) -> datetime:
    """把窗口起点对齐到请求粒度。1d 用 UTC 日——与 Gold 的 ``business_date`` 一致。"""

    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    if granularity == "5m":
        return value.replace(minute=value.minute - value.minute % 5, second=0, microsecond=0)
    if granularity == "1h":
        return value.replace(minute=0, second=0, microsecond=0)
    return value.replace(hour=0, minute=0, second=0, microsecond=0)


def _series_from_gold(
    rows: Sequence[Mapping[str, Any]],
    *,
    dim_columns: Sequence[str],
    value_columns: Sequence[str],
    granularity: str,
    adjusted: bool,
) -> list[dict[str, Any]]:
    """把 Gold 行按维度聚成契约的 ``series``。

    关键点：全省汇总行（维度为 ``*``）**必须单独成一条 series**，不能和明细行
    一起求和——那样会把汇总值和明细值加在一起，数字直接翻倍。
    """

    buckets: dict[tuple[Any, ...], dict[str, Any]] = {}
    for row in rows:
        dim_id = "|".join(str(row.get(c) or ALL_SCOPE) for c in dim_columns)
        key = (dim_id, _bucket(row["window_start"], granularity))
        slot = buckets.setdefault(key, {"dimId": dim_id, "points": {}})
        point = slot["points"].setdefault(key[1], {"t": _iso(key[1])})
        for column in value_columns:
            camel = _camel(column)
            value = row.get(column)
            if value is None:
                continue
            point[camel] = point.get(camel, 0) + value

    series: dict[str, dict[str, Any]] = {}
    for (dim_id, _), slot in buckets.items():
        entry = series.setdefault(dim_id, {"dimId": dim_id, "dimName": None, "points": []})
        entry["points"].extend(slot["points"].values())
    for entry in series.values():
        entry["points"].sort(key=lambda p: p["t"])
    return list(series.values())


def _camel(name: str) -> str:
    head, *rest = name.split("_")
    return head + "".join(part.title() for part in rest)


def _dim_current(src: IcebergSource, dim: str) -> list[dict[str, Any]]:
    ref = TableRef("lh_dim", dim)
    from pyiceberg.expressions import EqualTo

    try:
        return src.rows(ref, row_filter=EqualTo("is_current", True))
    except ApiError:
        return []


def _downsample(points: Sequence[Mapping[str, Any]], limit: int) -> list[Mapping[str, Any]]:
    """等间隔抽稀，首尾必留。比"取前 N 个"好：后者会把轨迹截成半条线。"""

    if len(points) <= limit:
        return list(points)
    step = (len(points) - 1) / (limit - 1)
    picked = [points[round(i * step)] for i in range(limit)]
    picked[0], picked[-1] = points[0], points[-1]
    return picked


def _simplify(points: Sequence[Mapping[str, Any]]) -> list[Mapping[str, Any]]:
    """Douglas-Peucker 抽稀（容差 ~10 米）。

    轨迹点密集时前端画线是浪费：相邻点位移不到一个像素。用经纬度近似
    平面（1 度≈111km）计算垂距，容差 1e-4 度 ≈ 11 米。
    """

    if len(points) < 3:
        return list(points)

    def xy(p: Mapping[str, Any]) -> tuple[float, float]:
        return (
            _float(p.get("lon") if p.get("lon") is not None else p.get("longitude")) or 0.0,
            _float(p.get("lat") if p.get("lat") is not None else p.get("latitude")) or 0.0,
        )

    def perp(pt: tuple[float, float], a: tuple[float, float], b: tuple[float, float]) -> float:
        (x, y), (x1, y1), (x2, y2) = pt, a, b
        dx, dy = x2 - x1, y2 - y1
        if dx == 0 and dy == 0:
            return math.hypot(x - x1, y - y1)
        return abs(dy * x - dx * y + x2 * y1 - y2 * x1) / math.hypot(dx, dy)

    def dp(seq: list[Mapping[str, Any]], eps: float) -> list[Mapping[str, Any]]:
        if len(seq) < 3:
            return list(seq)
        a, b = xy(seq[0]), xy(seq[-1])
        worst, index = 0.0, 0
        for i in range(1, len(seq) - 1):
            d = perp(xy(seq[i]), a, b)
            if d > worst:
                worst, index = d, i
        if worst <= eps:
            return [seq[0], seq[-1]]
        left = dp(seq[: index + 1], eps)
        right = dp(seq[index:], eps)
        return left[:-1] + right

    return dp(list(points), 1e-4)


def _encode_polyline(points: Sequence[Mapping[str, Any]]) -> str:
    """Google encoded polyline（精度 1e-5）。前端地图库直接能解。"""

    def enc(value: int) -> str:
        value = ~(value << 1) if value < 0 else (value << 1)
        out = ""
        while value >= 0x20:
            out += chr((0x20 | (value & 0x1F)) + 63)
            value >>= 5
        return out + chr(value + 63)

    out: list[str] = []
    prev_lat = prev_lon = 0
    for p in points:
        lat = _float(p.get("lat") if p.get("lat") is not None else p.get("latitude")) or 0.0
        lon = _float(p.get("lon") if p.get("lon") is not None else p.get("longitude")) or 0.0
        ilat, ilon = round(lat * 1e5), round(lon * 1e5)
        out.append(enc(ilat - prev_lat))
        out.append(enc(ilon - prev_lon))
        prev_lat, prev_lon = ilat, ilon
    return "".join(out)


def _to_traj_summary(row: Mapping[str, Any]) -> dict[str, Any]:
    return {
        "cid": row.get("cid"),
        "plateMasked": row.get("plate_masked"),
        "enterTime": _iso(row.get("enter_time")),
        "exitTime": _iso(row.get("exit_time")),
        "enterStation": row.get("enter_station"),
        "exitStation": row.get("exit_station"),
        "pointCount": row.get("point_count"),
        "completionStatus": row.get("completion_status") or "UNKNOWN",
        "routeScope": row.get("route_scope") or "UNKNOWN",
        "trajectoryVersion": row.get("trajectory_version"),
    }
