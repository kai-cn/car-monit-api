# C · Round 4 正式投票

> 环境重置后重建；投票、条件与多数共识结论沿用复位前版本。

- 投票人：独立会话 C（红队/一致性）
- 对象：`round3/architecture-v0.2.2.md`、`round3/spec-v0.2.2.md`
- 依据：`round3/redteam-review-v0.2.2.md`、`round4/A-vote.md`、`round4/B-vote.md`、`00-process.md`

## 1. 投票结果

- **Architecture v0.2.2：CONDITIONAL**
- **Spec v0.2.2：CONDITIONAL**

两票均不是 APPROVE：B4/B6/B3/B1/B2 仍有 5 处逐字不一致，452 矩阵/OpenAPI/Metric Registry 仍是骨架，MVE 未执行。也不是 REJECT：架构决定（Bronze 单一权威、`vehicleRef` 在线查询、fail-closed、`approvalToken`、DB 选主、`bronze_start_at`）稳定，剩余问题可机械关闭。

两票 CONDITIONAL 的共同理由：五处差异都不改变架构决定，但会在联调层产生 404/405、双 leader 双写、跨租户撞键、gap 表不可落盘、token 越界；因此不能 APPROVE。若现在 REJECT，会把可机械修复的字段问题升级为方向重开，成本过高。

## 2. 条件（5 条，均可关闭/可验收）

**设计基线条件（v0.2.3 文本同步，M1 冻结前必须清零）**

1. **B4 统一 `approvalToken`**：`exp` 600/900 二选一；`orgScopes/orgScope`、`type/exportType`、`timeRange/timeFrom,timeTo`、`fields/fieldsHash` 统一；introspection 在 `POST /api/backend/v1/approvals/{approvalId}/verify` 与 `GET /internal/approvals/{approvalId}` 中二选一。验收：MVE-3 用同一 token 通过，另一版实现必须 404/403。
2. **B6+B3 统一 DDL/缓存键**：`leader_epoch` 的 `owner/owner_id`、`lease_until`、锁 key `car-monit-scheduler` vs `car-monit:scheduler` 只留一版；缓存键 `dbp:{env}:{tenant}:...` 与 `dbp:{env}:{domain}:{metricVersion}:{tenant}:...` 只留一版。验收：MVE-5 按唯一 DDL 建表；跨租户同 org/permVersion 撞键=0。
3. **B1+B2 统一语义**：`pre_bronze_gap` 采用 `from_offset/to_offset` 还是 `gap_from/gap_to`、按 topic 还是按 partition，必须二选一；`plateToken` 按架构 `:112`“仅湖仓输出”，删除 Spec `:218-219,241,410` 的在线响应字段；补 R3-1 DELETE 审计行（Bronze 1、`ingest_audit=1`，Spec `:519-525` 缺）。验收：MVE-1/2/6 只有一种结果。

**实施前条件（不阻断设计基线，阻断 M1 开发冻结/生产）**

4. **D-01～D-06 落盘**：452 行矩阵、10 端点完整 OpenAPI（examples、`additionalProperties:false`、错误样例）、`metric-page-inventory.csv`、`metric-fixtures.csv`、5 个 DDL、`REBUILD`/`payloadHash` 实现证据、UUM/approvalToken/JWKS 签字（Spec 附录 C `:916-925`）。关闭证据必须是 v0.2.3 diff + D-01～D-06 文件 + MVE 记录三者齐全，仅改措辞不算关闭；未完成不得宣称 C-P0-5/6 关闭，不得冻结 M1。
5. **业务/安全签字**：`pre_bronze_gap` 可接受范围、`M5-B`/`dws_*` 退出、PII/保留期、RTO/RPO/成本。未签前 Bronze 只能称“自 `bronze_start_at` 起权威”，导出/归档保持 fail-closed。

## 3. C-P0-1..8 最终状态

| P0 | 文本 | 实施 | 业务/签字 |
|---|---|---|---|
| C-P0-1 鉴权 | 部分（B3 缓存键待统一） | 未关闭 | UUM 接口/Owner |
| C-P0-2 归档/Bronze | 部分（B1 gap 字段、DELETE 审计行） | 未关闭 | `pre_bronze_gap` 待签 |
| C-P0-3 Backend 第二面 | 部分（As-Is 矩阵未落盘） | 未关闭 | 生产基线/写路径签字 |
| C-P0-4 plateKey/cid | 部分（B2 `plateToken` 输出） | 未关闭 | PII/tenantScope |
| C-P0-5 452/契约 | 未关闭（矩阵/OpenAPI 骨架） | 未关闭 | 指标口径待签 |
| C-P0-6 Metric Registry | 未关闭（Registry/fixtures 骨架） | 未关闭 | 业务待签 |
| C-P0-7 ES 门禁 | 已关闭（Runbook） | 未关闭（`REBUILD`/`payloadHash`） | — |
| C-P0-8 可运维性 | 部分（B6 DDL、dws-worker 部署表） | 未关闭 | 导出审批/安全 |

其中 C-P0-5/6 是唯一仍为“未关闭”的文本项；其余是“部分”，差异均可机械消除，不需要重开架构方向。

## 4. 对“3/3 CONDITIONAL”的表态

**接受。** 按 `00-process.md` 的 2/3 规则，三票均为 CONDITIONAL，结论应正式表述为：

> **多数共识：设计基线有条件通过；生产实施不通过。**

这不是 APPROVE：5 处文本不一致、D-01～D-06 未落盘、MVE 未跑。也不是 REJECT：架构方向与 P0 决定稳定，条件可机械关闭。三方 CONDITIONAL 只授权“M0 准备、v0.2.3 文本同步、MVE 准备”，不授权 M1 开发冻结或任何生产变更。

## 5. 最终建议

1. **先做 v0.2.3 文本同步**（条件 1–3），以 diff=0 为关闭证据；不要先写代码再改契约。
2. **并行 M0 准备**：生产版本、Backend Kafka consumer 是否启用、Redis 生产者、452 矩阵。
3. **跑 MVE-1/2/3/5/6/7/11**，并补 D-01～D-06；MVE 记录与文本 diff 同为关闭证据。
4. **推动业务/安全签字**（条件 5），尤其是 `pre_bronze_gap` 与 `M5-B`。
5. **不建议**直接进入 M1 开发冻结；**也不建议**停止项目。若 v0.2.3 后 5 处文本仍不一致，下一轮应改投 REJECT，避免“条件永久悬空”。

**一句话**：v0.2.2 可以作为设计基线继续，但不能作为生产实施或 M1 冻结依据；下一步是 v0.2.3 文本同步 + M0/MVE，而不是直接开工。
