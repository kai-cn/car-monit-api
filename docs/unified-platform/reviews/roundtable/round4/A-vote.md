# A · Round 4 投票

- 投票人：独立会话 A（架构负责人）
- 对象：`round3/architecture-v0.2.2.md`、`round3/spec-v0.2.2.md`
- 依据：`round3/redteam-review-v0.2.2.md` §5 的 5 条逐字不一致、§3 的 R3 关闭判定、§6 MVE
- 规则：`00-process.md` Round 4；CONDITIONAL 必须列可关闭、可验收的阻断条件

---

## 1. 对 Architecture v0.2.2 的票

**投票：CONDITIONAL**

架构决定本身（Bronze 单一权威、`vehicleRef` 在线查询、fail-closed、`approvalToken`、DB 选主、`bronze_start_at`）不需要重开；问题只在“与 Spec 的逐字形状”。条件如下：

| # | 条件（可验收） | 验收 |
|---|---|---|
| A1 | **B4 统一 `approvalToken`**：`exp` 600/900 二选一；claims 命名 `orgScopes/orgScope`、`type/exportType`、`timeRange/timeFrom,timeTo`、`fields/fieldsHash` 统一；introspection 端点与方法（`POST /verify` 或 `GET /internal/approvals`）统一 | MVE-3 用同一 token 双向调用 200，另一版实现必须 404/403 |
| A2 | **B6 统一 `leader_epoch`**：`owner/owner_id`、`lease_until`、锁 key `car-monit-scheduler` vs `car-monit:scheduler` 只保留一版；补完整 DDL/Owner | MVE-5 按唯一 DDL 建表；2 副本 `kill -9` 后旧 leader 0 写 |
| A3 | **B3 统一缓存键**：段顺序/段名/`scopeHash` 拆分只保留一版 | 跨租户同 org/permVersion 撞键测试=0；缓存命中不跨租户 |
| A4 | **B1 统一 `pre_bronze_gap`**：`from_offset/to_offset` 与 `gap_from/gap_to` 二选一；按 topic 与按 partition 二选一；gap 表可落盘 | MVE-1 产出同一张 gap 表；业务 Owner 签字；无 DB 回填 |
| A5 | **B2 统一 `plateToken` 在线输出**：要么允许 `plate:token` 响应并写入权限模型，要么架构禁止且 Spec 删除响应字段 | MVE-2 只有一种结果；隐私边界评审通过 |
| A6 | **R3-1 DELETE 审计行 + B8 产物**：Spec 行数表补 DELETE=`ingest_audit` 1 行；`REBUILD`/`payloadHash` 代码与报告在 activate 前完成 | MVE-6 行数一致；MVE-7 报告通过 |

> A6 中 DELETE 审计行是文本残留，不单独阻断 B7；但未补则 MVE-1 必失败。

## 2. 对 Spec v0.2.2 的票

**投票：CONDITIONAL**

| # | 条件（可验收） | 验收 |
|---|---|---|
| S1 | 同 A1–A5 的五处逐字统一（Spec 为唯一文本源） | 两份文档 diff 为 0；MVE-2/3/5 各跑一次 |
| S2 | **落盘 452 行矩阵、10 端点完整 OpenAPI（examples、`additionalProperties:false`、错误样例）、Metric Registry 与 fixtures CSV** | CI 空值=0；contract test 通过；C-P0-5/6 可验收 |
| S3 | **补 R3-1 DELETE 行**：§7.2.2 行数表增加 DELETE 重放（Bronze 1、`ingest_audit` 1 `DELETE_TOMBSTONE`），MVE-1 同步 | MVE-6 与表一致 |
| S4 | **补 `dws-worker` 部署单元表**：Owner/副本/锁 key/迁移顺序 | 部署清单签字；MVE-4 通过 |
| S5 | **B8 实施前产物**：`REBUILD` 版本域代码、`payloadHash` 对账实现与报告；不能只写 Runbook | MVE-7 通过；activate 前有报告 |
| S6 | **签字项**：UUM `org-scopes` 接口 Owner（O-02）、`pre_bronze_gap` 业务 Owner、`approvalToken` 签名/ introspect 接口 Owner | 三份签字文件；未签则 fail-closed/403 |

## 3. B1/B2/B3/B4/B6 残留不一致的定性

**不构成“阻断设计基线”，构成“实施前必须同步的文本条件”，但阻断 M1 开发冻结。**

理由：五处差异都是命名、字段形状、DDL 列名、锁 key、响应可选字段，不改变架构决定；机械可合，不需要重开设计。但它们在联调层会产生真实故障：B4 导致 600/900s 过期与 404，B6 导致双 leader 双写，B3 导致跨租户撞键，B1 导致 offset/timestamp 混用，B2 导致 token 泄漏。故应作为两票的条件，而不是 REJECT 理由；在 M1 冻结前必须清零。若 Round 4 后仍不合，下一轮应改投 REJECT，避免“条件永久悬空”。

## 4. 最终 P0 关闭状态表

| P0 | 文本 | 实施 | 业务/签字 |
|---|---|---|---|
| C-P0-1 鉴权 | 已关闭（B3 同文） | 未关闭 | UUM Owner 待签 |
| C-P0-2 归档/Bronze | 已关闭（B1/R3-1） | 未关闭 | `pre_bronze_gap` 待签 |
| C-P0-3 Backend 第二面 | 已关闭（矩阵/去写化） | 未关闭 | 矩阵 Owner 待签 |
| C-P0-4 plateKey/cid | 已关闭（双键） | 未关闭 | PII/tenantScope 待签 |
| C-P0-5 452/契约 | **未关闭**（矩阵/OpenAPI 未落盘） | 未关闭 | 指标口径待签 |
| C-P0-6 Metric Registry | **未关闭**（Registry/fixtures 未落盘） | 未关闭 | 业务待签 |
| C-P0-7 ES | 已关闭（Runbook） | 未关闭（`REBUILD`/`payloadHash`） | — |
| C-P0-8 可运维性 | **部分关闭**（B4/B6 不一致） | 未关闭 | 安全/审批待签 |

## 5. 共识表述

**接受“3/3 CONDITIONAL = 设计基线有条件通过、生产实施不通过”。** 这不是 APPROVE：五处逐字不一致、452/Registry 未落盘、MVE 未跑；也不是 REJECT：架构决定稳定、条件可机械关闭。三方 CONDITIONAL 只授权“M0/M1 准备与文本修订”，不授权“M1 开发冻结”或任何生产变更。Round 4 后若需 APPROVE，至少先关闭 A1–A5/S1–S3 并提交 MVE-1/2/3/5/6 证据；生产实施仍需 A6/S4–S6 与灾备/容量验收。
