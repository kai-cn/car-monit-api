"""湖仓基座服务（Bronze 归档）。

对外只暴露三件事：
- `IngestPipeline`：Kafka → 契约校验 → Bronze Iceberg；
- `create_app`：只读运维 API（健康检查/指标/对账/维护计划）；
- `cli`：`lakehouse bootstrap|ingest|serve|maintain|reconcile|doctor`。

设计说明见同目录 README。
"""

from __future__ import annotations

__version__ = "1.0.0"
__all__ = ["__version__"]
