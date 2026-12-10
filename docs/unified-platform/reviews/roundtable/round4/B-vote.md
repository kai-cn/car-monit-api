# B · Round 4 正式投票

- 投票人：独立会话 B（Spec/接口迁移）
- 对象：`round3/spec-v0.2.2.md`、`round3/architecture-v0.2.2.md`
- 依据：C 的 `redteam-review-v0.2.2.md`（5 条文本阻断 + 3 条非阻断残留）、00-process 的 2/3 规则

## 1. 对 Spec v0.2.2 的投票

**CONDITIONAL**。理由：R3-1～R3-6 的语义已收敛，但存在 5 处与架构逐字不一致，且 452 矩阵/OpenAPI/Metric Registry 仍为骨架。附 6 条可关闭条件：

1. **B4 `approvalToken` 统一**：Spec 改为架构的 `exp≤600s`、`orgScopes`、`type`、`timeRange`、`fields`，introspection 改为 `POST /api/backend/v1/approvals/{approvalId}/verify`；MVE-3 按同一 claims 验签。
2. **B6 `leader_epoch` 统一**：Spec 采用架构锁 key `car-monit-scheduler` 等，DDL 采用含 `lease_until` 的版本（或两文统一用 `updated_at+30s`）；MVE-5 用同一 DDL/锁名。
3. **B3 缓存键统一**：Spec 改为架构的 `dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{tz}:{cutoff}:{queryHash}`，删除 `orgScopeHash/sectionScopeHash` 拆分或两文同时改。
4. **B1 gap 字段统一**：`pre_bronze_gap` 以架构的 `from_offset/to_offset/event_count_estimate/cause/signed_by/signed_at` 为准，Spec 的 timestamp 只作派生展示；补 R3-1 的 DELETE 审计行（Bronze 1、`ingest_audit=1 DELETE_TOMBSTONE`）。
5. **B2 `plateToken` 统一**：按架构“仅湖仓输出”，删除 Spec 响应可选 `plateToken` 字段；保留 `plateMasked`，MVE-2 重跑。
6. **实施产物**：D-01～D-06 落盘（452 矩阵、10 端点完整 OpenAPI、`metric-page-inventory.csv`、`metric-fixtures.csv`、5 个 DDL、REBUILD/payloadHash 实现证据）；未完成不得 M1。

## 2. 对 Architecture v0.2.2 的投票

**CONDITIONAL**。附 6 条条件：

1. **B4 同源**：架构 §1.4 与 Spec §9.4.1 使用同一 claims/`exp`/verify 端点；不能一份 600s、一份 900s。
2. **B6 同源**：架构 §1.5 的 `leader_epoch` 与 Spec §9.5 统一字段和锁 key，并明确 `lease_until` 或 `updated_at+30s` 的租约算法。
3. **B3 同源**：缓存键模板与 Spec 二选一，逐字段一致。
4. **B1/B2 同源**：`pre_bronze_gap` 采用 offset 粒度；`plateToken` 明确“在线响应不返回”，并同步 Spec。
5. **部署与残留**：补 `dws-worker` 到统一部署表（Owner=Backend、1–2 副本、DB 锁）；补 R3-1 DELETE 审计行；删除 A §1.7 已过时的 5 项“Spec 未同步”表述。
6. **实施前产物**：B8 的 `REBUILD` 版本域与 `payloadHash` 对账仍只算文本；在 D-05 实现证据前，不得宣称 ES 可重建或 Spec 可开发冻结。

## 3. B1/B2/B3/B4/B6 残留不一致的定性

**不构成对“设计基线”的阻断，构成对“实施冻结/M1 开工”的阻断。** 五项均是同一决策的字段名、端点方法、键序、gap 表示或输出范围差异，不是方向分歧；因此不应 REJECT。但 B4 的 claims/端点、B6 的 DDL/锁名、B3 的键序、B1 的 offset/timestamp、B2 的 token 输出任一未统一，联调必出现 404/405、双 leader 写、跨租户撞键、gap 表不可落盘或 PII 越界，必须在 v0.2.3/开工冻结前逐字同步，不能留到编码阶段“各按一份文档实现”。

## 4. 最终 P0 关闭状态表（C-P0-1..8）

| P0 | 文本关闭 | 实施未关闭 | 业务待签 |
|---|---|---|---|
| C-P0-1 AuthN/AuthZ | 部分（B3 缓存键待统一） | 是 | 是（UUM 接口/Owner） |
| C-P0-2 归档/Bronze | 部分（B1 gap 字段、DELETE 审计行） | 是 | 是（gap 范围/签字） |
| C-P0-3 Backend 第二数据面 | 是 | 是 | 是（生产基线/写路径） |
| C-P0-4 plateKey/cid | 部分（B2 plateToken 输出） | 是 | 是（PII/映射） |
| C-P0-5 452/契约 | 部分（矩阵/OpenAPI 未落盘） | 是 | 否 |
| C-P0-6 指标字典/双跑 | 部分（Registry/fixtures 未落盘） | 是 | 是（指标公式） |
| C-P0-7 ES 门禁 | 是（B8 文本） | 是（REBUILD/payloadHash） | 否 |
| C-P0-8 可运维性 | 部分（B6 DDL、dws-worker 部署表） | 是 | 是（导出审批） |

## 5. 投票口径与条件关闭

- 本票只对“文本/契约”投票，不对尚未执行的 MVE 投票；CONDITIONAL 表示“设计基线可接受、实施冻结不通过”。
- C 的 5 条阻断成立；A §1.7 的 6 项中 5 项引用 v0.2.1 旧行号，不成立，不作为本轮条件（仅 `dws-worker` 部署表一项部分成立）。
- 上述每条条件的关闭证据 = **v0.2.3 文本 diff + D-01～D-06 对应产物 + MVE 记录**，三者缺一不关闭；仅“改措辞”不算关闭。
- 若 Round 4 出现任一 REJECT，应回到 Round 3 先修 §1 的五处逐字不一致，再重投；当前不建议 REJECT。
- 本票不新增 P0，也不缩减 `C-P0-1..8`；条件 1–6 只收敛文本、DDL 与交付物，不改变架构方向。

## 6. 结论

- **Spec v0.2.2：CONDITIONAL；Architecture v0.2.2：CONDITIONAL。**
- 接受“3/3 CONDITIONAL = 设计基线有条件通过、生产实施不通过”；不等于 APPROVE，也不建议 REJECT。
- 最大风险仍是 `pre_bronze_gap` 业务不签或 Archive 晚于 Kafka 保留，导致 Bronze 只能 forward-only，不能称完整权威。
