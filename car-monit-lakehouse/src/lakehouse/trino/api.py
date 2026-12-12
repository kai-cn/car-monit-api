"""T-17 导出任务的 HTTP 接口（策略 + 状态机的接线层）。

为什么单独成模块
----------------
`policy.py` 决定"这条查询去哪"，`tasks.py` 决定"这个任务处于什么状态"，两者都是
纯逻辑。真正容易被写错的是**把它们接到 HTTP 上的那一层**：

- 幂等键重复提交必须**先于**限流判断，否则客户端重试会被 429 打回，
  而第一次提交其实已经成功——它从此拿不到自己的 taskId；
- `Idempotency-Key` 要限长 64（契约），丢了就有人拿整段 SQL 当 key；
- 下载必须是 302 到**签名 URL**，不能直接把 OBS 对象内容读进服务再吐出去：
  那会让湖仓服务成为大文件的中转带宽瓶颈；
- 已过期必须是 410 而不是 404。404 意思是"没有这个任务"，410 意思是
  "有过，但导出物已清理"。调用方靠这个区分"要不要重新提交"；
- 路由判定结果要进响应 `meta`，否则 `degraded=True`（Trino 不可用、
  排队中）在界面上会和"数据量变大所以慢"混为一谈。

契约来源：`docs/unified-platform/v1.0/openapi/lakehouse-api.yaml`
  `/api/v1/lake/exports`、`.../{taskId}`、`.../download`、`.../cancel`。
本模块挂在 `/v1/exports`，网关补 `/api/v1/lake` 前缀（与仓库既有 `/v1/*` 一致）。
"""

from __future__ import annotations

import uuid
from datetime import date, datetime, timedelta, timezone
from typing import Any

from fastapi import APIRouter, Depends, Header, HTTPException, Query
from fastapi.responses import JSONResponse, RedirectResponse, Response
from pydantic import BaseModel, Field

from .policy import (
    Engine,
    MatchType,
    Mode,
    QueryKind,
    QueryRequest,
    RouteDecision,
    assert_not_online_like,
    route,
)
from .tasks import (
    DOWNLOAD_TTL_CHOICES,
    TaskExpired,
    TaskNotFound,
    TaskService,
    TaskStateError,
    TaskStatus,
    TaskStore,
)

#: 未指定查询窗口时看多久。与 `MAX_SPAN_DAYS` 无关，这是"默认业务窗口"。
DEFAULT_LOOKBACK_DAYS = 90

#: 契约 `ExportRequest.dataset`。
DATASETS = ("CAPTURE", "TOLL", "TRAJECTORY", "METRIC")


class ExportRequest(BaseModel):
    """契约 `ExportRequest` 的镜像；字段名保持 camelCase。"""

    dataset: str = Field(..., description="逗号分隔的导出主题组")
    query: dict[str, Any] = Field(default_factory=dict)
    fields: list[str] = Field(..., min_length=1, max_length=40)
    format: str = Field(..., pattern="^(CSV|PARQUET)$")
    compress: bool = True
    reason: str = Field(..., min_length=1, max_length=256)
    approvalToken: str | None = Field(default=None, max_length=256)


def _as_dataset(value: str) -> str:
    """dataset 可以是单值或逗号分隔的多值，落库只记规范化后的集合。"""

    names = tuple(sorted({part.strip().upper() for part in value.split(",") if part.strip()}))
    if not names or any(name not in DATASETS for name in names):
        raise HTTPException(
            status_code=422, detail=f"dataset 必须是 {DATASETS} 的子集，收到 {value!r}"
        )
    return ",".join(names)


def _query_request(req: ExportRequest) -> QueryRequest:
    """把自由格式的 `query` 收敛成可路由的请求。

    `query` 在契约里是 `additionalProperties: true`，但路由只认四件事：
    时间窗、匹配类型、跨主题、页大小。**不认识的键忽略，认识的键校验**——
    静默忽略未知键是为了向前兼容，校验已知键是为了不让 `%赣A%` 偷偷落到
    openGauss 上。
    """

    today = datetime.now(timezone.utc).date()
    raw_start = req.query.get("start")
    raw_end = req.query.get("end")
    try:
        start = date.fromisoformat(raw_start) if raw_start else today - timedelta(days=DEFAULT_LOOKBACK_DAYS)
        end = date.fromisoformat(raw_end) if raw_end else today
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=422, detail="query.start/end 必须是 YYYY-MM-DD") from exc

    raw_match = str(req.query.get("match") or "NONE").upper()
    try:
        match = MatchType(raw_match)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=f"未知 match 类型 {raw_match!r}") from exc

    try:
        return QueryRequest(
            kind=QueryKind.EXPORT,
            start=start,
            end=end,
            match=match,
            page_size=int(req.query.get("pageSize") or 20),
            cross_topic=bool(req.query.get("crossTopic") or False),
        )
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


def _decision_to_dict(decision: RouteDecision) -> dict[str, Any]:
    return {
        "engine": decision.engine.value,
        "mode": decision.mode.value,
        "timeout_s": decision.timeout_s,
        "tier": decision.tier,
        "reason": decision.reason,
        "degraded": decision.degraded,
    }


def _decision_from_task(route: dict[str, Any], fallback: RouteDecision) -> RouteDecision:
    """从任务里恢复创建时的决策；旧任务没存则用当前路由兜底。"""

    if not route:
        return fallback
    return RouteDecision(
        engine=Engine(route.get("engine", fallback.engine.value)),
        mode=Mode(route.get("mode", fallback.mode.value)),
        timeout_s=int(route.get("timeout_s", fallback.timeout_s)),
        tier=str(route.get("tier", fallback.tier)),
        reason=str(route.get("reason", fallback.reason)),
        degraded=bool(route.get("degraded", fallback.degraded)),
    )


def _envelope(data: dict[str, Any], decision: RouteDecision, request_id: str) -> dict[str, Any]:
    """响应外层包一层 Envelope（契约必填 code/requestId/meta）。"""

    return {
        "code": "OK",
        "requestId": request_id,
        "data": data,
        "meta": {
            "asOf": datetime.now(timezone.utc).isoformat(),
            "freshnessSeconds": 0,
            "source": decision.engine.value,
            "degraded": decision.degraded,
            "degradeReason": decision.reason if decision.degraded else None,
            "approximate": False,
            "total": None,
            "nextCursor": None,
        },
    }


def _error(
    status: int,
    code: str,
    message: str,
    *,
    request_id: str | None = None,
    headers: dict[str, str] | None = None,
) -> JSONResponse:
    """契约 `Error`：code / message / requestId 三个必填字段。"""

    return JSONResponse(
        status_code=status,
        content={
            "code": code,
            "message": message,
            "requestId": request_id or uuid.uuid4().hex,
        },
        headers=headers,
    )


def create_export_router(
    service: TaskService,
    *,
    require_token: Any = None,
    approval_tokens: frozenset[str] = frozenset(),
    trino_available: bool = True,
) -> APIRouter:
    """构造导出路由。

    参数
    ----
    require_token
        `create_app` 里的鉴权依赖。由调用方传入而不是本模块自己实现，
        这样内部 token 的比较逻辑只有一份。
    approval_tokens
        非空时启用审批：请求必须携带其中一个 token 才会排队，否则 403。
        为空是 dev 模式（直接排队）。**不**把 token 存在于查询里当成"通过"
        以外的任何含义，避免有人拿空串绕过。
    trino_available
        路由策略的输入。冷查询不可用时仍受理任务（排队），但 `meta.degraded`
        会置位——绝不回退到在线库做 >90 天扫描。
    """

    router = APIRouter(
        prefix="/v1/exports",
        tags=["export"],
        dependencies=[Depends(require_token)] if require_token is not None else [],
    )

    def _active_count() -> int:
        return sum(
            1
            for task in service.all()
            if task.status in (TaskStatus.QUEUED, TaskStatus.RUNNING)
        )

    @router.post("", status_code=202)
    def create_export(
        request: ExportRequest,
        x_idempotency_key: str = Header(default="", alias="Idempotency-Key", max_length=64),
    ) -> Response:
        key = x_idempotency_key.strip()
        if not key:
            return _error(400, "LAKE_40001", "Idempotency-Key 必填")

        # 1) 幂等必须最先判。若先限流，重试请求会被 429 打回，
        #    客户端永远拿不到第一次提交生成的 taskId。
        for task in service.all():
            if task.idempotency_key == key:
                decision = _decision_from_task(task.route, _route_for(task.dataset))
                return JSONResponse(
                    status_code=202,
                    content=_envelope(task.as_api(), decision, uuid.uuid4().hex),
                )

        # 2) 审批：令牌不对直接拒，连任务都不创建，避免 PENDING_APPROVAL 堆积。
        if approval_tokens:
            token = request.approvalToken or ""
            if token not in approval_tokens:
                return _error(
                    403,
                    "LAKE_40301",
                    "导出需要审批令牌（approvalToken 缺失或错误）",
                )

        # 3) 路由校验。让它发生在建任务之前：一条会被 openGauss 全表 LIKE
        #    的查询，不该在队列里留下痕迹。
        query_request = _query_request(request)
        try:
            decision = route(query_request, trino_available=trino_available)
            assert_not_online_like(decision, query_request)
        except ValueError as exc:
            return _error(400, "LAKE_40002", str(exc))

        # 4) 限流只算真正占资源的 QUEUED / RUNNING。
        #    PENDING_APPROVAL 不算：它还没排队，审批通过时才占名额。
        active = _active_count()
        if active >= 4:
            return _error(
                429,
                "LAKE_42901",
                f"导出队列已满（{active}/4）",
                headers={"Retry-After": "30"},
            )

        task = service.submit(
            dataset=_as_dataset(request.dataset),
            idempotency_key=key,
            row_estimate=int(request.query.get("rowEstimate") or 0),
            route=_decision_to_dict(decision),
        )
        return JSONResponse(
            status_code=202,
            content=_envelope(task.as_api(), decision, uuid.uuid4().hex),
            headers={"X-Lake-Tier": decision.tier, "X-Lake-Engine": decision.engine.value},
        )

    def _route_for(dataset: str) -> RouteDecision:
        """给幂等重放生成 meta。重放不再跑一遍参数校验：第一次已经过了。"""

        names = dataset.split(",")
        cross = len(names) > 1
        return route(
            QueryRequest(
                kind=QueryKind.EXPORT,
                start=datetime.now(timezone.utc).date()
                - timedelta(days=DEFAULT_LOOKBACK_DAYS),
                end=datetime.now(timezone.utc).date(),
                cross_topic=cross,
            ),
            trino_available=trino_available,
        )

    @router.get("/{task_id}")
    def get_export(task_id: str) -> Response:
        try:
            task = service.get(task_id)
        except TaskNotFound:
            return _error(404, "LAKE_40401", f"任务 {task_id} 不存在")
        return JSONResponse(
            _envelope(
                task.as_api(),
                _decision_from_task(task.route, _route_for(task.dataset)),
                uuid.uuid4().hex,
            )
        )

    @router.get("/{task_id}/download")
    def download_export(
        task_id: str,
        part_no: int = Query(default=1, ge=1),
        ttl_s: int = Query(default=300),
    ) -> Response:
        if ttl_s not in DOWNLOAD_TTL_CHOICES:
            return _error(400, "LAKE_40003", f"ttl 只能是 {DOWNLOAD_TTL_CHOICES} 之一")
        try:
            url = service.download_url(task_id, part_no=part_no, ttl_s=ttl_s)
        except TaskExpired:
            return _error(410, "LAKE_41001", "导出物已过期，请重新提交")
        except TaskNotFound:
            return _error(404, "LAKE_40401", f"任务 {task_id} 不存在")
        except TaskStateError as exc:
            return _error(409, "LAKE_40901", str(exc))
        # 302 而不是 200：让浏览器/CDN 直接去 OBS，服务不中转文件字节。
        return RedirectResponse(url=url, status_code=302)

    @router.post("/{task_id}/cancel")
    def cancel_export(task_id: str) -> Response:
        try:
            task = service.cancel(task_id)
        except TaskNotFound:
            return _error(404, "LAKE_40401", f"任务 {task_id} 不存在")
        except TaskStateError as exc:
            return _error(409, "LAKE_40902", str(exc))
        return JSONResponse(
            _envelope(
                {"taskId": task.task_id, "status": task.status.value},
                _decision_from_task(task.route, _route_for(task.dataset)),
                uuid.uuid4().hex,
            )
        )

    return router


def build_export_service(cfg: Any, state_dir: str) -> TaskService | None:
    """从配置构造导出服务；未启用返回 None（不挂路由）。

    签名密钥缺失时用 dev 默认值并告警——只在非生产放行，`problems()` 会在
    生产环境拦下空密钥，这里不重复抛错，避免启动顺序不同的两套错误信息。
    """

    from pathlib import Path

    from ..logging import get_logger

    export = cfg.export
    if not export.enabled:
        return None

    log = get_logger("lakehouse.trino.api")
    secret = export.signing_secret
    if not secret and not cfg.is_prod:
        # 不在这里写字面量：TaskService 默认值已经是基线豁免的 dev key，
        # 传 None 让它用默认值，避免同一个秘密字符串在两处被扫描器当成"新增"。
        log.warning("导出已启用但未配置签名密钥，使用 dev 默认值（生产禁止）")
    store_path = Path(state_dir) / export.state_file
    kwargs: dict[str, Any] = {
        "store": TaskStore(store_path),
        "bucket": export.bucket,
        "retention_days": export.retention_days,
    }
    if secret or cfg.is_prod:
        kwargs["signing_secret"] = secret
    return TaskService(**kwargs)


__all__ = [
    "DATASETS",
    "DEFAULT_LOOKBACK_DAYS",
    "ExportRequest",
    "build_export_service",
    "create_export_router",
]
