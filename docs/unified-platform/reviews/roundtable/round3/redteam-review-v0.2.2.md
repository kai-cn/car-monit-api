# C · v0.2.2 红队复核

> 环境重置后重建；结论、阻断项与投票沿用复位前版本。

- 对象：`round3/architecture-v0.2.2.md`、`round3/spec-v0.2.2.md`
- 输入：`architecture-v0.2.2 §1.7`、`redteam-review-v0.2.1.md`、`consensus-map.md`、Spec v0.1、证据索引
- 规则：事实给文件:行；只写本文件，不改源码。

## 1. 结论

v0.2.2 已把 R3-1～R3-6 的**语义**基本收敛：Bronze 每次追加 + `ingest_audit`、`vehicleRef` body 端点、fail-closed、`approvalToken`、`dws-worker`、DB 选主 + `leader_epoch`、`bronze_start_at` 都已写入两份文档。**但 A 的 §1.7“6 处未同步”大部分已过时**：6 项中 5 项在 Spec v0.2.2 已同步，只有 `dws-worker` 部署清单一项部分成立。真正的不一致已转移到 **B4 claims/端点、B6 DDL、B3 缓存键、B1 gap 字段、B2 plateToken 响应**。

**投票：架构 v0.2.2 = CONDITIONAL；Spec v0.2.2 = CONDITIONAL。** 若 A/B 同投 CONDITIONAL，则 3/3 为“多数共识 = 有条件通过设计基线，不通过生产实施”，不是 APPROVE。

另需指出：A §1.7 的 6 项中 5 项已过时，说明“摘要行号”不能作为 Round 4 证据；建议 A/B 以两份 v0.2.2 的实际 diff 为准，不再引用 v0.2.1 行号。

## 2. A §1.7 六处“未同步”逐条核验

| A 的说法 | v0.2.2 事实 | 判定 |
|---|---|---|
| 1. `VehicleRef` 仅 `scheme/value`（`:204`） | Spec `:204` 已含 `partialPlate`、`plateColor`；架构 §1.2 `:100-107` 同 | **不成立（A 行号已过时）** |
| 2. UUM 仍写“只允许 30s 本地缓存”（`:298`） | Spec `:297-298` 明确“仅缓存 UUM 成功 200 响应；UUM 不健康即使缓存未过期也 503”；与架构 §1.3 `:127-129` 一致 | **不成立** |
| 3. 导出仅 `approvalId`，无 token/introspection（`:647,657`） | Spec §9.4.1 `:692-698` 已有 `approvalToken`、JWKS 验签、introspection；`:700-726` 有 `export_task` DDL | **不成立** |
| 4. 选主写“DB 或 Redis”（`:683`） | Spec §9.5 `:753-754` 已明确“唯一 DB advisory lock，不使用 Redis 锁”；`:756-768` 有 `leader_epoch` DDL | **不成立** |
| 5. 部署清单无 `dws-worker`/Owner | Spec `:635,640` 有 `dws-worker`/Owner/1–2 副本/DB lock；但 Spec 没有架构 §8.1 那种统一部署表 | **部分成立**（文本已提，部署表缺失） |
| 6. 只有 `pre_bronze_gap`，无 `bronze_start_at`（`:524`） | Spec §7.1.1 `:439-471` 已有 `bronze_start_at`、`pre_bronze_gap` DDL 与权威边界 | **不成立** |

> 结论：A 的 §1.7 不能作为“Spec 未同步”的证据；它引用的是 v0.2.1 旧文本。应以本表为准。

## 3. R3-1～R3-6 关闭情况

| R3 | 判定 | 依据/残留 |
|---|---|---|
| **R3-1 B7** | **部分关闭** | 架构 §1.1 `:34-78`、Spec §7.2.1 `:504-515` 已统一“每次追加 + `is_duplicate/duplicate_of` + `ingest_audit`”。残留：架构 `:76` 要求 DELETE 重放写 1 条 `DELETE_TOMBSTONE` 审计；Spec §7.2.2 `:519-525` 行数表**没有 DELETE 行**，MVE-1 `:825` 只写“DELETE 1 行 tombstone”，未写 `ingest_audit=1`。 |
| **R3-2 B2** | **部分关闭** | 路径/body 已统一：架构 §1.2 `:82`、Spec `:188` 都是 `POST /api/v1/portal/vehicles/trajectory` + body `vehicleRef`；`VehicleRef` 字段在两边都有 `partialPlate/plateColor`（架构 `:100-107`、Spec `:204`）。残留：`plateToken` 响应冲突（见 §4 #5）。 |
| **R3-3 B3** | **文本关闭，条件 UUM 签字** | fail-closed 已同文：架构 `:127-129`、Spec `:297-298` 都是“缓存只用于 UUM 健康成功响应；不健康即使未过期也 503”。UUM 路由/Owner 仍待 O-02、`architecture-v0.2.2:454`。 |
| **R3-4 B4** | **部分关闭** | `approvalToken`/introspection 已存在（架构 §1.4 `:139-160`；Spec §9.4.1 `:692-698`），但 claims/端点/有效期不一致（见 §4 #1）。 |
| **R3-5 B5/B6** | **部分关闭** | `dws-worker` 已入 Spec `:635,640` 与架构 §8.1 `:388`；但 `leader_epoch` DDL 与锁 key 不一致（见 §4 #2）。 |
| **R3-6 B1** | **部分关闭** | `bronze_start_at`/`pre_bronze_gap` 已同文（架构 §1.6 `:184-191`；Spec §7.1.1 `:439-471`）。残留：gap 字段/粒度不一致（见 §4 #3）。 |
| B8 | **文本关闭、实现未** | 命令/Owner/预算/回退在架构 `:403-417` 与 Spec `:775-804` 基本一致；`REBUILD`/`payloadHash` 仍是实施前产物，Spec `:797` 与架构 `:417` 自述“未实现”。 |

## 4. 架构 vs Spec 仍不一致清单

**阻断（5 条）**

| # | 不一致 | 证据 | 为什么阻断 |
|---|---|---|---|
| 1 | **B4 `approvalToken` claims/端点不一致**：架构 `exp≤600s`、`orgScopes`、`type`、`timeRange`、`fields`、`POST /api/backend/v1/approvals/{approvalId}/verify`；Spec `exp≤900s`、`orgScope`、`exportType`、`timeFrom/timeTo`、`fieldsHash`、`GET /internal/approvals/{approvalId}` | 架构 `:148-160`；Spec `:694-696` | API 验签与 introspection 无法同时按两份文档实现；会直接导致有效审批被 403 或过期策略不一致。 |
| 2 | **B6 `leader_epoch` DDL/锁 key 不一致**：架构 `(lock_name, epoch, owner, updated_at)`、锁 key `car-monit-scheduler`；Spec `(lock_name, epoch, owner_id, lease_until, updated_at)`、`car-monit:scheduler` | 架构 `:169-179`；Spec `:754-768` | 同一 DB 表/锁名不一致，旧 leader fencing 与续租无法实现。 |
| 3 | **B1 `pre_bronze_gap` 字段/粒度不一致**：架构 `from_offset/to_offset/event_count_estimate/cause/signed_by/signed_at`、`bronze_start_at` “按 topic”；Spec `gap_from/gap_to timestamptz/reason/estimated_rows/business_owner/status`、PK `(source_system, source_topic, partition)` | 架构 `:186-189`；Spec `:442-465` | offset 与 timestamp 不可互换；按 topic 与按 partition 的缺口范围不同，无法生成同一张 gap 表。 |
| 4 | **B3 缓存键模板不一致**：架构 `dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`；Spec `dbp:{env}:{domain}:{metricVersion}:{tenant}:{orgScopeHash}:{sectionScopeHash}:...:{tz}:...` | 架构 `:328`；Spec `:265` | 段顺序、段名、scopeHash 拆分都不同；跨租户/跨权限缓存键无法保证一致，存在串数据风险。 |
| 5 | **B2 `plateToken` 在线响应矛盾**：架构 §1.2 `:112` 写“`plateToken` 仅湖仓分析输出”；Spec `:241,410` 与 OpenAPI `:218-219` 允许作为响应可选字段（需 `plate:token`） | 架构 `:112`；Spec `:218-219,241,410` | 一边禁止在线输出、一边允许；这是隐私边界与权限模型的直接冲突。 |

**非阻断（文本残留/实施前产物）**

| # | 不一致 | 证据 | 处理 |
|---|---|---|---|
| 6 | R3-1 DELETE 审计行：架构 `:76` 要求 1 条 `DELETE_TOMBSTONE`；Spec 行数表 `:519-525` 无 DELETE 行，MVE-1 `:825` 只写 tombstone | 架构 `:76`；Spec `:519-525,825` | 补 Spec 行；不阻断整体 B7，但 MVE-1 会失败 |
| 7 | `dws-worker` 部署表：架构 §8.1 有统一表；Spec 只在 §9.0/§9.5 文字提及 | 架构 `:381-390`；Spec `:635,640,755` | Spec 补部署单元/Owner/副本；属实施前产物 |
| 8 | B8 step 0：架构只 `GET /api/v3/es/status`；Spec 加 `GET /api/v3/es/readiness` | 架构 `:409`；Spec `:783` | 非阻断，命令集合以 Spec 为准即可 |
| 9 | `export_task`/`bronze_start_at`/`pre_bronze_gap` DDL：Spec 有，架构只有字段/概念 | Spec `:442-465,700-726`；架构 `:186-189` | 架构引用 Spec DDL 即可，非阻断 |

## 5. 最终阻断项（5 条）

1. **B4 approvalToken 契约统一**：`exp` 600/900、`orgScopes/orgScope`、`type/exportType`、`timeRange/timeFrom/to`、`fields/fieldsHash`、introspection 端点与方法必须二选一。
2. **B6 leader_epoch/锁 key 统一**：`owner/owner_id`、`lease_until`、锁 key `car-monit-scheduler` vs `car-monit:scheduler` 必须逐字一致；补完整 DDL/Owner。
3. **B3 缓存键统一**：架构 `:328` 与 Spec `:265` 的段顺序/段名/scopeHash 拆分二选一；否则跨租户缓存键不可验证。
4. **B1 gap 字段/粒度统一**：`from_offset/to_offset` vs `gap_from/gap_to`、按 topic vs 按 partition 必须二选一；否则 `pre_bronze_gap` 表无法落盘。
5. **B2 plateToken 在线输出统一**：要么架构改为“允许 `plate:token` 响应”，要么 Spec 删除 `plateToken` 响应字段；不能一边禁止一边允许。

> 说明：R3-1 DELETE 审计行、dws-worker 部署表、B8 `REBUILD`/`payloadHash` 属“文本残留/实施前产物”，不是当前 5 条文本阻断；但未补齐前不能投 APPROVE。

**五处不一致的后果判断**：B4 会让同一 `approvalToken` 在架构实现下 600s 过期、Spec 实现下 900s，且 introspection 方法不同，联调必然出现 404/405；B6 会让 scheduler 与 `dws-worker` 使用不同锁名，旧 leader 与 new leader 可同时写；B3 会让同一权限请求产生两份缓存，跨租户可能撞键；B1 会把 offset 当 timestamp（或反之），gap 表无法落盘；B2 会让 `plateToken` 在部分实现中泄漏到在线响应。以上均为阻断，不是文档美化。

## 6. MVE（验证 R3 修复）

| MVE | 验证 | 判定 |
|---|---|---|
| MVE-1 | `bronze_start_at`/`pre_bronze_gap`：Archive 在 retention 后启动，检查 gap 表字段是 offset 还是 timestamp、粒度是 topic 还是 partition；业务签字；无 DB 回填 | 字段/粒度与任一份文档不一致=失败 |
| MVE-2 | `vehicleRef`：`POST /api/v1/portal/vehicles/trajectory` body 全牌/部分牌 200、`plateMasked`；`hmac:v*` 入参 400；`plateToken` 仅在 `plate:token` 下返回 | 与架构“仅湖仓输出”冲突=失败（需先裁决 #5） |
| MVE-3 | `approvalToken`：共享 token full→403；无 token→403；有效 token→200；`exp=600/900`、claims 名称、`POST verify` vs `GET /internal/approvals` 分别测试 | 任一份文档实现即失败另一份；必须统一 |
| MVE-4 | `dws-worker`/M5-B：停 API `stats/etl` 与 Backend legacy，跑目标页；列出 M5 与 M5-B 失败页 | 车辆域与本地业务域混淆=失败 |
| MVE-5 | leader/fencing：按架构 DDL 与 Spec DDL 各建表，2 副本 `kill -9`；旧 leader 恢复后 0 写；锁 key 两版 | 任一 DDL/锁 key 不可用=失败 |
| MVE-6 | Bronze 行数：INSERT×3、INSERT+UPDATE、空版本、同 sourceVersion 不同 payload、DELETE 重放；核对 Bronze/`is_duplicate`/`ingest_audit` | DELETE 审计行 1 条未实现=失败 |

## 7. 投票与共识

- **架构 v0.2.2：CONDITIONAL。** 条件：§5 的 1–5 条文本统一；B8 `REBUILD`/`payloadHash` 与 D-01～D-06 作为实施前产物。
- **Spec v0.2.2：CONDITIONAL。** 条件同上；另补 R3-1 DELETE 审计行、`dws-worker` 部署表、452 矩阵/Metric Registry 落盘。
- **多数共识**：若 A/B 同投 CONDITIONAL，则 3/3 CONDITIONAL，按 00-process 应表述为“**有条件通过设计基线，不通过生产实施**”；APPROVE 不成立，REJECT 亦无必要。若任一投 REJECT，需回到 Round 3 修 §5 五条后再投。

**最终判断**：v0.2.2 已具备“设计基线”的条件，但还不是“可实施契约”。A 的 §1.7 不应继续作为阻断依据；真正需要修的是 B4/B6/B3/B1/B2 五处逐字不一致，以及 R3-1 的 DELETE 审计行和 B8 的实现产物。因此本版 v0.2.2 只能作为 Round 4 的 CONDITIONAL 底稿，须再修一版并复核，不能作为 M1 开发冻结版。
