"""Trino 冷查询：>90 天的精确检索与异步模糊检索。

归属：A-湖仓 / T-17。详见 ``docs/unified-platform/write-domains.md``。

边界：

1. **Trino 不进在线大屏**：每次扫对象存储 P95 秒级，交互式大屏由 StarRocks 承接（ADR-004）。
2. **>90 天模糊检索是异步的**：提交任务 → 结果落 OBS → 发签名 URL。
   产品必须接受"历史模糊检索不即时"这个前提，不要在同步接口里等 Trino。
3. **任何情况都不回退 ``openGauss LIKE``**：那是把在线库当分析引擎用（ADR-030）。
4. **权限**：catalog/schema/table 授权 + 视图 + 会话属性 + 资源组，四层都要有，
   不能只靠"没人会查"。
5. **结果文件有生命周期**：签名 URL 过期即删，不留长期可下载链接。

验收：按窗口分档 SLO；任务可续跑；结果文件过期清理可验证。

实现落点
--------
- `policy`：**去哪查**。纯函数，把 02 §10.1 的路由表写成可断言的结论，
  并钉住"包含式模糊禁止回退 openGauss `LIKE`"这条硬规则。
- `tasks`：**怎么跑完**。幂等提交、断点续跑、签名下载、过期回收。

两者都不依赖真实 Trino 集群：策略是查表，任务状态机是内存/文件对象。
真正的 `TrinoAdapter`（HTTP 客户端、SQL 生成、游标翻页）属于在线服务侧
（`pro-business-api` 的 `query` 包），不在本仓实现——本仓只提供"湖仓侧要
按什么规则把活派给 Trino"以及"派过去之后任务长什么样"。
"""

from __future__ import annotations

from .policy import (
    AUDIT_TIMEOUT_S,
    MAX_PAGE_SIZE,
    MAX_SPAN_DAYS,
    TRINO_MAX_CONCURRENCY,
    Engine,
    MatchType,
    Mode,
    QueryKind,
    QueryRequest,
    RouteDecision,
    RouteError,
    assert_not_online_like,
    route,
    tier_slo,
)
from .tasks import (
    DEFAULT_DOWNLOAD_TTL,
    DEFAULT_RETENTION_DAYS,
    DOWNLOAD_TTL_CHOICES,
    ExportFile,
    ExportTask,
    TaskExpired,
    TaskNotFound,
    TaskService,
    TaskStateError,
    TaskStatus,
    TaskStore,
    render_task_table,
)

__all__ = [
    "AUDIT_TIMEOUT_S",
    "DEFAULT_DOWNLOAD_TTL",
    "DEFAULT_RETENTION_DAYS",
    "DOWNLOAD_TTL_CHOICES",
    "Engine",
    "ExportFile",
    "ExportTask",
    "MAX_PAGE_SIZE",
    "MAX_SPAN_DAYS",
    "MatchType",
    "Mode",
    "QueryKind",
    "QueryRequest",
    "RouteDecision",
    "RouteError",
    "TRINO_MAX_CONCURRENCY",
    "TaskExpired",
    "TaskNotFound",
    "TaskService",
    "TaskStateError",
    "TaskStatus",
    "TaskStore",
    "assert_not_online_like",
    "render_task_table",
    "route",
    "tier_slo",
]
