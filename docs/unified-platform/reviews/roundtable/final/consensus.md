> **仓库副本说明**：本文件原生成于 `/workspace/audit/` 审核工作区。仓库内副本位于 `docs/unified-platform/reviews/`；文中 `/workspace/audit/...` 路径对应本目录的 `evidence/`、`roundtable/` 等副本，三仓代码需按基线 commit 单独检出后复核。

# 最终共识：统一架构与接口迁移 v0.2.2

- 日期：2026-12-10
- 参与：A 架构、B Spec、C 红队（3 个独立会话）
- 投票：3/3 CONDITIONAL
- 正式结论：**设计基线有条件通过；生产实施不通过；不批准 M1 开发冻结**

---

## 1. 多数共识表述

> 三方一致认为：v0.2.2 的架构方向与关键决定已稳定，可以作为设计基线继续；但当前文本仍存在 5 处逐字不一致，C-P0-5/6 产物未落盘，MVE 未执行，业务/安全签字未完成。因此只授权 M0 准备、v0.2.3 文本同步与 MVE 准备，不授权 M1 开发冻结、生产发布或任何生产变更。

这不是 APPROVE：
- 5 处文本不一致（B4/B6/B3/B1/B2）；
- 452 行矩阵、10 端点完整 OpenAPI、Metric Registry/fixtures 仍是骨架；
- `REBUILD`/`payloadHash` 实现证据缺失；
- UUM/approvalToken/JWKS、`pre_bronze_gap`、PII/保留期、RTO/RPO/成本未签字。

这也不是 REJECT：
- 架构决定稳定：Bronze 单一权威、在线 `vehicleRef`、fail-closed、`approvalToken`、DB 选主、`bronze_start_at`；
- 剩余问题以字段/端点/DDL/键序/产物为主，可机械关闭，不需要重开方向。

## 2. v0.2.2 的稳定决定

> 注意：以下是三方认可的**最终方向**；v0.2.2 文本仍有 5 处逐字不一致（见 R4-1～R4-3），必须在 v0.2.3 同步。不能把本节当作“v0.2.2 全文已对齐”的证明。

1. **归档权威**：Bronze 只由独立 Kafka Archive Consumer 写入；`ods_raw_event_archive` 不是 Bronze 权威、v1 不做 DB 回填；Bronze 权威自 `bronze_start_at` 起，`pre_bronze_gap` 单独列明并需业务签字。
2. **在线车牌**：在线查询使用 `vehicleRef`（`LEGACY_PLATE` + `partialPlate/plateColor`）；`plateToken` 仅作为湖仓分析输出，v1 不建 token 反查库、不提供 token 在线查询。
3. **身份**：Portal UUM → BFF RS256 JWT → API JWKS 验签；fail-closed，无 UUM 则 503；`orgScopes=[]` 拒绝；`/base/**`、`/api/v1/portal/**`、`/api/v1/large/sync/**` 纳入保护。
4. **导出**：用户导出必须用户 JWT + Backend 签发的 `approvalToken` + API introspection；共享 `X-Internal-Token` 不得用于用户导出。
5. **Backend 边界**：Backend 是管理端/编排/API 消费，不直查底层事实库；现有 Kafka/ODS/ES/软删/分区链路列为 As-Is 第二数据面，按“冻结→迁读→迁写→退役→证明”去写化。
6. **Gold/`dws_*`**：M5 只约束车辆指标域；逃费/稽核/收入/预警 `dws_*` 归 Backend 本地业务域，单列 `M5-B`，不与“API 唯一入口”混写。
7. **ES**：五步门禁（bootstrap→backfill→readiness+reconcile→activate→rollback）；`engine=legacy/sync=false/reconcile=false` 是基线；`REBUILD` 版本域与 `payloadHash` 对账在 activate 前完成。
8. **调度**：API 多实例前先拆 scheduler/materializer；DB advisory lock + `leader_epoch` fencing，30s 租约/10s 续租/≤60s 切换；`dws-worker` 入部署清单。
9. **Bronze**：append-only；每次投递写一行，物理键 `ingest_id`；逻辑重复 `is_duplicate/duplicate_of`；`ingest_audit` 记录重复/冲突/DELETE；空 `sourceVersion` 统一 `SOURCE_VERSION_UNKNOWN`；`payloadHash` 按 JCS 五字段。

## 3. 关闭条件（R4-1～R4-5）

| ID | 条件 | 关闭证据 |
|---|---|---|
| R4-1 | 统一 `approvalToken`：exp 600/900 二选一；claims 命名、introspection 端点/方法统一 | v0.2.3 diff=0；MVE-3 同一 token 通过；另一版 404/403 |
| R4-2 | 统一 `leader_epoch` DDL/锁 key/租约算法；统一缓存键（含 tenant） | v0.2.3 diff=0；MVE-5 唯一 DDL；跨租户撞键=0 |
| R4-3 | 统一 `pre_bronze_gap`（offset 粒度）与 `plateToken` 仅湖仓输出；补 DELETE 审计行 | v0.2.3 diff=0；MVE-1/2/6 只有一种结果 |
| R4-4 | 落盘 D-01～D-06：452 行矩阵、10 端点完整 OpenAPI、metric inventory/fixtures、5 个 DDL、REBUILD/payloadHash 证据、UUM/approvalToken/JWKS 签字 | 文件存在 + CI 空值=0 + contract test + MVE-7 |
| R4-5 | 业务/安全签字：`pre_bronze_gap`、`M5-B`/`dws_*`、PII/保留期、RTO/RPO/成本 | 签字文件；未签则 fail-closed/403，Bronze 仅称“自 bronze_start_at 起权威” |

## 4. C-P0-1..8 状态

| P0 | 文本 | 实施 | 业务/签字 |
|---|---|---|---|
| C-P0-1 鉴权 | 部分 | 未关闭 | UUM 接口/Owner |
| C-P0-2 归档/Bronze | 部分 | 未关闭 | `pre_bronze_gap` 待签 |
| C-P0-3 Backend 第二面 | 部分 | 未关闭 | 生产基线/写路径签字 |
| C-P0-4 plateKey/cid | 部分 | 未关闭 | PII/tenantScope |
| C-P0-5 452/契约 | **未关闭** | 未关闭 | 指标口径待签 |
| C-P0-6 Metric Registry | **未关闭** | 未关闭 | 业务待签 |
| C-P0-7 ES 门禁 | 已关闭 | 未关闭（REBUILD/payloadHash） | — |
| C-P0-8 可运维性 | 部分 | 未关闭 | 导出审批/安全 |

## 5. 残余风险（不因文本关闭而消失）

1. **`pre_bronze_gap`**：Kafka retention（full 168h、upgrade 24h）短于 Archive Consumer 停机/追平窗口时，Bronze 只能 forward-only，不能称完整历史；必须业务签字并监控。
2. **UUM/JWKS 未证**：UUM 全量 org 接口、JWKS 托管/轮换/吊销、时钟偏差未确认；未确认前 fail-closed。
3. **PII/保留期**：Bronze 明文字段、`plate_raw`、导出文件、审计留存仍需安全/合规签字；HMAC 轮换未设计。
4. **`dws_*` 边界**：逃费/稽核/收入/预警继续由 Backend 本地业务域提供，M5-B 退出条件未签；与“API 唯一入口”存在边界张力。
5. **单一写入者**：As-Is 矩阵与去写化顺序目前靠部署约束，不是强制机制；需要 CI/DDL/网络策略证明。
6. **容量/SLO**：5k–10k events/s 目标与实测（2 vCPU 600–1,000/s、4 核 5.5k–6.4k/s）仍需容量 BOM 与压测；RTO/RPO/成本未定。
7. **多语言实现**：Java 权威实现已建议，但生产部署清单/parity 门禁未落盘；非权威实现不得对外提供生产路由。

## 6. 下一步（按顺序）

1. **v0.2.3 文本同步**：只做 R4-1～R4-3，目标 diff=0；不写业务代码。
2. **M0 基线**：确认 Portal 生产版本、Backend Kafka consumer 是否启用、Redis Key 真实生产者、452 行矩阵。
3. **MVE-1/2/3/5/6/7/11**：归档修订/不阻塞、vehicleRef、approvalToken、leader fencing、Bronze 键、ES 重建、业务 gap。
4. **D-01～D-06 落盘**：452 矩阵、OpenAPI、metric inventory/fixtures、5 个 DDL、REBUILD/payloadHash 实现、UUM/审批/JWKS 签字。
5. **业务/安全签字**：`pre_bronze_gap`、`M5-B`/`dws_*`、PII/保留期、RTO/RPO/成本。
6. 上述完成后再评审是否批准 M1；当前不批准 M1 冻结、不批准生产变更。

## 7. 产物索引

- 流程：`/workspace/audit/roundtable/00-process.md`
- Round 1：`round1/A-architecture-review.md`、`round1/B-spec-review.md`、`round1/C-redteam-review.md`
- Round 2：`round2/A-cross-review.md`、`round2/B-cross-review.md`、`round2/C-cross-review.md`、`round2/consensus-map.md`
- Round 3：`round3/architecture-v0.2*.md`、`round3/spec-v0.2*.md`、`round3/redteam-review-v0.2*.md`
- Round 4：`round4/A-vote.md`、`round4/B-vote.md`、`round4/C-vote.md`、`round4/votes.md`
- 最终：`final/consensus.md`、`final/architecture-v0.2.md`、`final/spec-v0.2.md`
- 原始独立审核：`/workspace/doc/接口分析/统一架构与接口迁移Spec-独立审核报告.md`
- 证据索引：`/workspace/audit/evidence/EVIDENCE-INDEX.md`
