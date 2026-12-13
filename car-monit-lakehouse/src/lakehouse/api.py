"""运维 API：健康检查、指标、状态、对账、维护计划。

**只读**，唯一的写动作是"生成对账报告"（不落表）与"生成维护计划"（不执行）。
真正的维护执行留在 CLI，需要人工带 `--execute`，避免一个 HTTP 请求删掉数据。

鉴权用 `X-Internal-Token`（与仓库既有内部接口一致），常量时间比较。
"""

from __future__ import annotations

import secrets
from dataclasses import dataclass
from datetime import date, datetime, timezone
from typing import Any, Callable

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST
from pyiceberg.catalog import Catalog
from pyiceberg.table import Table

from . import offsets as offsets_mod, schema
from .catalog import table_name, table_summary
from .config import Config
from .envelope import ContractValidator
from .logging import get_logger
from .maintenance import compaction_plan
from .metrics import Metrics
from .reconcile import reconcile
from .registry import Registry
from .query.router import create_query_router
from .trino.api import create_export_router
from .trino.tasks import TaskService

log = get_logger("lakehouse.api")


@dataclass
class ServiceContext:
    cfg: Config
    catalog: Catalog
    table: Table
    metrics: Metrics
    registry: Registry
    validator: ContractValidator
    stats: Callable[[], dict[str, Any]] | None = None
    # T-17 导出任务。可选：没配就不挂 /v1/exports，dev/单测无需 OBS。
    export_service: TaskService | None = None
    #: 审批令牌白名单；非空时导出必须带 approvalToken（契约 403）。
    export_approval_tokens: frozenset[str] = frozenset()
    trino_available: bool = True
    #: 媒体存储（可选）。没注入时 /media/* 返回 503 并说明原因，
    #: 而不是 200 + 空 URL——空 URL 会让前端渲染一个坏图，比报错更难查。
    media_store: Any = None
    #: 图片目录（ctl.image_catalog）。键里含日期分区，只有 mediaId 推不出对象键，
    #: 所以签 URL 前必须先查它。
    media_catalog: Any = None
    #: 重算入队回调（可选）。不注入时 /admin/recompute 返回 503。
    recompute_queue: Callable[[dict[str, Any]], dict[str, Any]] | None = None

    def fresh_table(self) -> Table:
        try:
            self.table.refresh()
        except Exception as exc:  # noqa: BLE001 - 刷新失败就用旧元数据回答
            log.warning("刷新表元数据失败", extra={"error": str(exc)})
        return self.table


def create_app(ctx: ServiceContext) -> FastAPI:
    app = FastAPI(
        title="car-monit-lakehouse",
        version="1.0.0",
        description="湖仓基座服务：Bronze 归档、对账与维护",
    )
    app.state.ctx = ctx

    def require_token(x_internal_token: str = Header(default="")) -> None:
        expected = ctx.cfg.api.token
        if not expected:
            return  # dev：未配置令牌，放行但启动日志已告警
        if not secrets.compare_digest(x_internal_token, expected):
            raise HTTPException(status_code=401, detail="invalid token")

    @app.get("/healthz", tags=["ops"])
    def healthz() -> dict[str, Any]:
        return {"status": "ok", "service": "car-monit-lakehouse", "env": ctx.cfg.env}

    @app.get("/readyz", tags=["ops"])
    def readyz() -> JSONResponse:
        checks: dict[str, Any] = {}
        ok = True
        try:
            table = ctx.fresh_table()
            snapshot = table.current_snapshot()
            checks["catalog"] = "ok"
            checks["table"] = table_name(table)
            if snapshot is None:
                checks["lastCommitAgeSeconds"] = None
                checks["note"] = "表尚无快照（新建或尚未写入）"
            else:
                age = datetime.now(timezone.utc).timestamp() - snapshot.timestamp_ms / 1000
                checks["lastCommitAgeSeconds"] = round(age, 1)
                if age > ctx.cfg.api.ready_max_commit_age_s:
                    ok = False
                    checks["freshness"] = (
                        f"最近提交 {round(age)}s 前，超过阈值 "
                        f"{ctx.cfg.api.ready_max_commit_age_s}s"
                    )
                else:
                    checks["freshness"] = "ok"
        except Exception as exc:  # noqa: BLE001
            ok = False
            checks["catalog"] = f"error: {exc}"
        body = {"status": "ready" if ok else "not_ready", "checks": checks}
        return JSONResponse(body, status_code=200 if ok else 503)

    @app.get("/metrics", tags=["ops"])
    def metrics() -> Response:
        return Response(content=ctx.metrics.render(), media_type=CONTENT_TYPE_LATEST)

    @app.get("/v1/status", tags=["admin"], dependencies=[Depends(require_token)])
    def status() -> dict[str, Any]:
        table = ctx.fresh_table()
        latest = offsets_mod.latest_batch(table)
        return {
            "env": ctx.cfg.env,
            "table": table_summary(table),
            "latestBatch": {
                "snapshotId": latest.get("snapshotId"),
                "batchId": latest.get("batchId"),
                "rows": latest.get("rows"),
                "timestampMs": latest.get("timestampMs"),
            },
            "committedOffsets": {
                f"{topic}/{partition}": value
                for (topic, partition), value in sorted(latest.get("offsets", {}).items())
            },
            "pipeline": ctx.stats() if ctx.stats else None,
            "registry": {
                "version": ctx.registry.version,
                "sources": len(ctx.registry),
                "topics": ctx.registry.topics(),
            },
        }

    @app.get("/v1/schema", tags=["admin"], dependencies=[Depends(require_token)])
    def get_schema() -> dict[str, Any]:
        return {
            "table": ctx.cfg.fqn,
            "partitionSpec": str(ctx.fresh_table().spec()),
            "columns": schema.describe(),
        }

    @app.post("/v1/reconcile", tags=["admin"], dependencies=[Depends(require_token)])
    def run_reconcile(
        start: date = Query(..., description="起始业务日（含）"),
        end: date = Query(..., description="结束业务日（含）"),
        topics: str = Query(default="", description="逗号分隔的主题过滤"),
        max_rows: int = Query(default=20_000_000, ge=1),
    ) -> dict[str, Any]:
        if end < start:
            raise HTTPException(status_code=400, detail="end 不能早于 start")
        if (end - start).days > 31:
            raise HTTPException(status_code=400, detail="单次对账区间不超过 31 天")
        table = ctx.fresh_table()
        report = reconcile(
            table,
            start,
            end,
            topics=[t for t in topics.split(",") if t] or None,
            max_rows=max_rows,
        )
        ctx.metrics.reconcile_runs.labels(result="ok" if report.ok else "gap").inc()
        return report.as_dict()

    @app.get("/v1/maintenance/plan", tags=["admin"], dependencies=[Depends(require_token)])
    def maintenance_plan(
        min_files: int = Query(default=4, ge=2),
        target_bytes: int = Query(default=268435456, ge=1),
    ) -> dict[str, Any]:
        table = ctx.fresh_table()
        plan = compaction_plan(table, min_files=min_files, target_bytes=target_bytes)
        plan["snapshots"] = len(table.snapshots())
        return plan

    @app.get("/v1/offsets", tags=["admin"], dependencies=[Depends(require_token)])
    def get_offsets() -> dict[str, Any]:
        table = ctx.fresh_table()
        recovered = offsets_mod.offsets_from_table(table)
        return {
            "source": "iceberg-snapshot",
            "offsets": {
                f"{topic}/{partition}": value
                for (topic, partition), value in sorted(recovered.items())
            },
        }

    # 湖仓业务查询 API（14 条）。与运维接口分开挂：运维接口是内部 token，
    # 业务接口将来要接 JWT + 权限点，前缀也不同（/api/v1/lake）。
    app.include_router(
        create_query_router(
            ctx,
            require_token=require_token,
            trino_available=ctx.trino_available,
            recompute_queue=ctx.recompute_queue,
        )
    )

    # T-17：冷查询导出。没注入 TaskService 就不挂——多数部署（只做归档）
    # 不需要 OBS/Trino，挂一个永远 503 的路由只会误导调用方。
    if ctx.export_service is not None:
        app.include_router(
            create_export_router(
                ctx.export_service,
                require_token=require_token,
                approval_tokens=ctx.export_approval_tokens,
                trino_available=ctx.trino_available,
            )
        )

    return app
