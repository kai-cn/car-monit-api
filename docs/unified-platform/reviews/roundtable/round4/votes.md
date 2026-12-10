# Round 4 投票汇总

- 日期：2026-12-10
- 投票对象：`round3/architecture-v0.2.2.md`、`round3/spec-v0.2.2.md`
- 规则：3 个独立会话，至少 2/3 同意；CONDITIONAL 必须列可关闭、可验收条件。

## 1. 投票结果

| 会话 | 角色 | Architecture v0.2.2 | Spec v0.2.2 | 条件数 |
|---|---|---|---|---:|
| A | 架构负责人 | CONDITIONAL | CONDITIONAL | 6 + 6 |
| B | Spec 负责人 | CONDITIONAL | CONDITIONAL | 6 + 6 |
| C | 红队/一致性 | CONDITIONAL | CONDITIONAL | 5 |

**多数结论（3/3）：设计基线有条件通过；生产实施不通过。**

这不是 APPROVE：仍有 5 处逐字不一致、D-01～D-06 未落盘、MVE 未跑，C-P0-5/6 文本未关闭。
这也不是 REJECT：架构决定（Bronze 单一权威、vehicleRef 在线查询、fail-closed、approvalToken、DB 选主、bronze_start_at）稳定，剩余问题可机械关闭。

## 2. 设计基线条件（v0.2.3 文本同步，M1 冻结前必须清零）

| ID | 条件 | 涉及 P0 | 关闭证据 |
|---|---|---|---|
| R4-1 | 统一 `approvalToken`：`exp` 600/900 二选一；`orgScopes/orgScope`、`type/exportType`、`timeRange/timeFrom,timeTo`、`fields/fieldsHash` 统一；introspection 端点/方法二选一 | C-P0-8 / C-P0-1 | v0.2.3 diff=0；MVE-3 用同一 token 通过；另一版实现 404/403 |
| R4-2 | 统一 `leader_epoch` DDL/锁 key/租约算法；统一缓存键模板（含 tenant） | C-P0-8 / C-P0-1 | v0.2.3 diff=0；MVE-5 按唯一 DDL 建表；跨租户撞键=0 |
| R4-3 | 统一 `pre_bronze_gap` 字段（offset 粒度）与 `plateToken` 仅湖仓输出；补 DELETE 审计行（Bronze 1、`ingest_audit=1 DELETE_TOMBSTONE`） | C-P0-2 / C-P0-4 | v0.2.3 diff=0；MVE-1/2/6 只有一种结果 |
| R4-4 | 落盘 D-01～D-06：452 行矩阵、10 端点完整 OpenAPI（examples/additionalProperties:false/错误样例）、`metric-page-inventory.csv`、`metric-fixtures.csv`、5 个 DDL、`REBUILD`/`payloadHash` 实现证据、UUM/approvalToken/JWKS 签字 | C-P0-5 / C-P0-6 / C-P0-7 | 文件存在 + CI 空值=0 + contract test + MVE-7 |
| R4-5 | 业务/安全签字：`pre_bronze_gap` 可接受范围、`M5-B`/`dws_*` 退出、PII/保留期、RTO/RPO/成本 | C-P0-2 / C-P0-3 / C-P0-4 / C-P0-8 | 签字文件；未签则 fail-closed/403，Bronze 只能称“自 bronze_start_at 起权威” |

## 3. P0 关闭状态（三方合并）

| P0 | 文本 | 实施 | 业务/签字 |
|---|---|---|---|
| C-P0-1 鉴权 | 部分（缓存键待统一） | 未关闭 | UUM 接口/Owner |
| C-P0-2 归档/Bronze | 部分（gap 字段、DELETE 审计行） | 未关闭 | `pre_bronze_gap` 待签 |
| C-P0-3 Backend 第二面 | 部分（As-Is 矩阵未落盘） | 未关闭 | 生产基线/写路径签字 |
| C-P0-4 plateKey/cid | 部分（plateToken 输出待统一） | 未关闭 | PII/tenantScope |
| C-P0-5 452/契约 | **未关闭**（矩阵/OpenAPI 骨架） | 未关闭 | 指标口径待签 |
| C-P0-6 Metric Registry | **未关闭**（Registry/fixtures 骨架） | 未关闭 | 业务待签 |
| C-P0-7 ES 门禁 | 已关闭（Runbook） | 未关闭（REBUILD/payloadHash） | — |
| C-P0-8 可运维性 | 部分（B4/B6/dws-worker） | 未关闭 | 导出审批/安全 |

## 4. 投票口径

- 本票只对“文本/契约”投票，不对尚未执行的 MVE 投票；CONDITIONAL = 设计基线可接受、实施冻结不通过。
- 关闭证据 = v0.2.3 文本 diff + D-01～D-06 产物 + MVE 记录，三者缺一不关闭；仅“改措辞”不算关闭。
- 若 v0.2.3 后 5 处文本仍不一致，下一轮应改投 REJECT，避免条件永久悬空。
- 三方 CONDITIONAL 只授权 M0 准备、v0.2.3 文本同步、MVE 准备，不授权 M1 开发冻结或任何生产变更。
