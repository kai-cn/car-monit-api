> **仓库副本说明**：本文件原生成于 `/workspace/audit/` 审核工作区。仓库内副本位于 `docs/unified-platform/reviews/`；文中 `/workspace/audit/...` 路径对应本目录的 `evidence/`、`roundtable/` 等副本，三仓代码需按基线 commit 单独检出后复核。

# 圆桌对抗审核总结：从独立审核到 v0.2.2 共识

- 日期：2026-12-10
- 参与：独立审核（主会话）+ A 架构 + B Spec + C 红队（3 个独立会话）
- 最终：3/3 CONDITIONAL；设计基线有条件通过，生产实施不通过
- 说明：工作区曾发生环境重置；Round 1–2、v0.2/v0.2.1 为按原结论/证据重建的等价版本，v0.2.2 与投票优先完整恢复。结论、P0、R3 阻断与投票未改变。

---

## 1. 过程

1. **主会话独立审核**：基于三仓代码/文档与证据索引，输出 6 P0 + 11 P1 + 13 P2，报告在 `/workspace/doc/接口分析/统一架构与接口迁移Spec-独立审核报告.md`。
2. **Round 1 独立对抗审核**：A/B/C 各自阅读 Spec、三仓代码、已有报告与证据，独立写报告；不互相参考。
3. **Round 2 交叉审核**：三方互读报告，核验证据、裁决分歧、合并 P0，形成 `round2/consensus-map.md`。
4. **Round 3 共同产出**：
   - v0.2：A 起草架构、B 起草 Spec；C 红队审核，判定 Spec REJECT（token 查询不可实现、归档回填矛盾、导出身份、调度单点等）。
   - v0.2.1：A/B 逐条回应 B1–B8；C 复核，仍有 6 条 R3 阻断。
   - v0.2.2：A/B 关闭 R3-1～R3-6；C 复核，剩 5 处文本不一致，但均为字段/端点/DDL/键序，不改变架构方向。
5. **Round 4 投票**：A/B/C 均投 CONDITIONAL；3/3 多数共识为“设计基线有条件通过，生产实施不通过”。

## 2. Round 1 的新增发现（超出原独立审核）

### 2.1 Backend 不是“只读管理端”，存在第二数据面（A）

原审核把 Backend 视为管理端/API 消费方；A 发现 Backend 代码实际包含：

- `SnapshotFlowKafkaConsumerV2` 消费 `ods-rt-szdn-snapshot-flow`，写 MySQL ODS 月分表并更新 `snapshot_flow` ES 索引；
- `PartitionMaintenanceTask` 维护月/日分区；
- `ZdataTrailFittingMapper.xml` 直接软删 `zdata_trail_fitting`；
- 配置中 Kafka/ES 默认开启。

这直接挑战 Spec 的“Backend 不直查事实库、API 唯一入口”。C/B 交叉核验后确认“第二数据面存在”，但指出分区任务用 PG 方言跑在 MySQL 上大概率不工作，需单独确认。最终列为 C-P0-3。

### 2.2 现有归档不能承载 Bronze（A/B/C）

- `ods_raw_event_archive` 与 ODS 写入在**同一 JDBC 事务**（`RawOdsJdbcSink.java:238-241`）；
- 表以 `event_id` 为主键，`ON CONFLICT DO NOTHING`，UPDATE 修订被静默丢弃；
- `EnvelopeParser` 直接拒绝 DELETE，DELETE 根本到不了归档；
- 表无分区、无保留策略、无 `source_version/payload_hash`，并有 `plate_raw` 明文；
- 因此“DB 归档作短期权威、再回填 Bronze”在保真性上不成立。

最终列为 C-P0-2；v0.2.2 决定：Bronze 只由 Kafka Archive Consumer 写入，DB 归档不是权威、v1 不回填，`pre_bronze_gap` 需业务签字。

### 2.3 `/base/**` 在代码层无鉴权（C）

- `InternalEndpointGuardConfig` 只保护 `/api/v3/**` 与 `/api/v1/large/export/**`；
- `/base/**`、`/api/v1/portal/**`、`/api/v1/large/sync/**` 不在保护范围；
- API 全仓无 Spring Security/JWT/用户组织权限，只有 `X-Internal-Token` 或回环。

最终列为 C-P0-1；v0.2.2 采用 UUM→BFF JWT→API JWKS，fail-closed，新路径纳入保护。

### 2.4 `cid` 依赖首事件到达顺序，且进入 ES `_id`（B/A）

- `cid = md5(plateKey + "|" + firstPointUuid)`；
- `TrailAggregateFunction` 在第一条事件到达时生成 cid；后续更早的迟到点只更新 `firstPointUuid`，不重算 cid；
- `SearchDocumentMapper.docId` + `BulkRequestBuilder` 证明 cid 进入 ES `_id`；
- 因此批量重算/换序重放不能稳定复现 cid，Spec 的“可从 Bronze 重建轨迹”不成立。

B 最初质疑 cid 是否进 ES `_id`，A 在 Round 2 提供证据后 B 撤回。最终列为 C-P0-4；v0.2.2 决定在线 cid 冻结，湖仓只新增 `plateToken` 输出，不做 token 在线查询。

### 2.5 ES 默认不可用/legacy（A/C）

- `traffic.query.engine=legacy`；
- `sync.enabled=false`、`reconcile.enabled=false`、`auto-create-index=false`、`attach-ilm=false`；
- 回灌与在线事件版本域不一致，对账只比 count。

最终列为 C-P0-7；v0.2.2 采用 ES 五步门禁（bootstrap→backfill→readiness+reconcile→activate→rollback），`REBUILD`/`payloadHash` 作为 activate 前产物。

### 2.6 API 多实例 vs 27 个无锁 `@Scheduled`（A/C）

- API 中 27 处 `@Scheduled`，全仓无 ShedLock/Redisson/leader election；
- Spec 却按 API 多实例设计；
- 导出任务存内存、文件落本机临时目录、API 侧无审批/审计。

最终列为 C-P0-8；v0.2.2 拆 scheduler/materializer，DB advisory lock + `leader_epoch`，导出改为用户 JWT + Backend approvalToken。

### 2.7 端点覆盖与指标字典（B）

- 452 个 Portal 端点中约 151 条可推断有处置，301 条完全空白；
- 大屏 180 条中约 111 条无处置结论；
- 约 160 个指标语义端点只对应 9 个 Gold 主题；
- 旧口径的单位/分母/硬编码（feeProfile 亿元、客货比 ×0.0001、`getYd` 288、服务区 31.04/1.84/3.06）未入册。

最终列为 C-P0-5/C-P0-6；v0.2.2 要求 452 行处置矩阵（100% 有处置码，不是 100% 迁移）、10 端点 OpenAPI、Metric Registry/fixtures、双跑阈值。

## 3. 对原独立审核的修正

| 原结论 | 修正 | 证据/原因 |
|---|---|---|
| P2-03 “eventId 未对齐” | **撤销** | 现格式 `IOTDA:{stateType}:{sourceKey}` 与 Spec 语义一致；改为 P2“sourceSystem 硬编码/跨源前缀注册” |
| P1-09 “没有迁移开关” | **部分修正** | Backend 已有 `FeatureSwitchService`/`GraySwitchProperties`/`ops-runbook-v3.md`；问题是 Spec 未引用、名称不一致、未覆盖 Portal/API 新指标 |
| P0-04 “trailtype 描述过时” | **部分修正** | Spec 已引用冲突文档；真正问题是漏引 `TrailTypePolicy` 与旧字段写入/回填/业务签字；保留 P0 迁移缺口，降文档缺口为 P1 |
| P0-06 “多语言 P0” | **降 P1** | 无生产部署证据；改为权威实现 ADR + 部署清单 + parity 门禁 |
| P0-03 “cid 用于 ES `_id` 无证据” | **维持并加强** | A 提供 `SearchDocumentMapper.docId` + `BulkRequestBuilder` 证据；B 撤回质疑 |
| 冷热搬移 P0 | **降 P1/P2** | `BillionLevelQueryService.archiveColdData` 全仓无调用方；是潜在能力，不是活动链路 |
| Backend“只读管理端” | **修正为第二数据面** | Kafka consumer/ODS/ES/软删/分区代码真实存在；但分区任务 PG 方言跑 MySQL 可能无效 |

## 4. v0.2.2 的关键决定

1. Bronze 只由独立 Kafka Archive Consumer 写；DB 归档不是权威、v1 不回填；`pre_bronze_gap` 需业务签字。
2. 在线查询 `vehicleRef`（LEGACY_PLATE）；`plateToken` 仅湖仓输出；v1 不做 token 反查/在线查询。
3. UUM→BFF RS256 JWT→API JWKS；fail-closed；`/base/**`、`/api/v1/portal/**`、`/api/v1/large/sync/**` 纳入保护。
4. 用户导出必须用户 JWT + Backend `approvalToken` + API introspection；共享 `X-Internal-Token` 退出用户导出。
5. Backend 去写化：冻结 Kafka/ODS/ES/分区 → 迁读 → 迁写 → 退役 → 证明；As-Is 矩阵为前置。
6. `dws_*` 归 Backend 本地业务域，M5 只约束车辆指标域，单列 M5-B。
7. ES 五步门禁；`engine=legacy/sync=false/reconcile=false` 是基线。
8. API 多实例前拆 scheduler/materializer；DB advisory lock + `leader_epoch`。
9. Bronze append-only：`ingest_id` 物理键、`is_duplicate/duplicate_of`、`ingest_audit`、`SOURCE_VERSION_UNKNOWN`、JCS `payloadHash`。

## 5. 最终条件（R4-1～R4-5）

1. B4 `approvalToken` claims/exp/introspection 统一。
2. B6+B3 `leader_epoch` DDL/锁 key/租约 + 缓存键统一。
3. B1+B2 `pre_bronze_gap` offset 粒度 + `plateToken` 仅湖仓输出 + DELETE 审计行。
4. D-01～D-06 落盘：452 矩阵、10 端点 OpenAPI、metric inventory/fixtures、5 个 DDL、REBUILD/payloadHash、UUM/审批/JWKS 签字。
5. 业务/安全签字：`pre_bronze_gap`、`M5-B`/`dws_*`、PII/保留期、RTO/RPO/成本。

## 6. 产物索引

- 流程：`/workspace/audit/roundtable/00-process.md`
- Round 1：`round1/A-architecture-review.md`、`round1/B-spec-review.md`、`round1/C-redteam-review.md`
- Round 2：`round2/A-cross-review.md`、`round2/B-cross-review.md`、`round2/C-cross-review.md`、`round2/consensus-map.md`
- Round 3：`round3/architecture-v0.2*.md`、`round3/spec-v0.2*.md`、`round3/redteam-review-v0.2*.md`
- Round 4：`round4/A-vote.md`、`round4/B-vote.md`、`round4/C-vote.md`、`round4/votes.md`
- 最终：`final/consensus.md`、`final/architecture-v0.2.md`、`final/spec-v0.2.md`
- 原始独立审核：`/workspace/doc/接口分析/统一架构与接口迁移Spec-独立审核报告.md`
- 证据索引：`/workspace/audit/evidence/EVIDENCE-INDEX.md`

## 7. 一句话结论

**v0.2.2 是一套方向正确、边界清晰、可继续演进的设计基线；但它还不是可生产实施或 M1 冻结的依据。下一步是 v0.2.3 文本同步 + M0 基线 + MVE，而不是直接开工。**
