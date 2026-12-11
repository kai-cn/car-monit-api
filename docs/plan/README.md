# 统一湖仓 v1 — 规划与过程文档

本目录存放项目的规划、任务拆解与过程报告，供并行开发 agent 直接检索。

## 任务派发入口（agent 优先读）

| 文件 | 用途 |
|---|---|
| [tasks/backlog.csv](tasks/backlog.csv) | 26 项任务总台账：id、优先级、波次、依赖、写域（write_scope）、交付物、验收命令、状态 |
| [tasks/agent-briefs.md](tasks/agent-briefs.md) | 每个任务的完整任务卡（目标 / 约束 / ADR / 交付物 / 自验步骤） |

派发时按 backlog 的 `write_scope` 划定 agent 可写边界；串行点（根 pom、迁移编号、v1.0/ 基线文档）见
`docs/unified-platform/write-domains.md` 与 `deploy/sql/unified-platform/NUMBERING.md`。

## 过程文档（按时间序）

| 文件 | 内容 |
|---|---|
| [unified-lakehouse-v1-架构梳理与任务拆解.md](unified-lakehouse-v1-架构梳理与任务拆解.md) | 全量架构梳理 + T-00…T-24 任务拆解来源 |
| [T-00-完成报告.md](T-00-完成报告.md) | 工程骨架与写域划分完成情况 |
| [评估-Boot4升级是否合并.md](评估-Boot4升级是否合并.md) | 为何不直接 merge jdk17 分支 + T-00b 任务由来 |
| [决策-JDK21与Flink作业取舍.md](决策-JDK21与Flink作业取舍.md) | JDK 21 落地决策 + 双 Flink Job 对比结论 |
| [过时代码清理-完成报告.md](过时代码清理-完成报告.md) | Kafka/Pulsar/Flink/RocketMQ 过时功能点删除依据与清单 |
| [启动测试报告-删除后影响验证.md](启动测试报告-删除后影响验证.md) | 删除后实际启动两个服务的验证结果 |

> 基线规格文档在 `docs/unified-platform/v1.0/`（唯一现行谱系）；旧谱系已冻结于 `spec-legacy/`。
