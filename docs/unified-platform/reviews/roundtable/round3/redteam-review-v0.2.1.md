# C · v0.2.1 红队复核

> 环境重置后重建；B1–B8、R3-1～R3-6 与投票沿用复位前版本。

- 对象：`round3/architecture-v0.2.1.md`、`round3/spec-v0.2.1.md`
- 输入：`round3/redteam-review-v0.2.md`、`round2/consensus-map.md`、Spec v0.1、`EVIDENCE-INDEX.md`
- 规则：事实给文件:行；只写本文件，不改源码。

## 1. 结论

v0.2.1 的进步是实质性的：B1 的“禁止 DB 回填”被写成唯一决定，B2 删除了 token 在线查询，B3 给出了 UUM/JWKS 契约，B4 统一了导出身份，B5 划清了 M5 范围，B6 给出了 leader/fencing，B7 明确了 Bronze 键，B8 给出了可执行命令。**但 B1–B8 没有任何一项“实现关闭”，且文本层仍有 4 处自相矛盾/不一致**，因此不能投 APPROVE。

**投票：架构 v0.2.1 = CONDITIONAL；Spec v0.2.1 = CONDITIONAL。** 条件见 §6；若 §5 的 6 条阻断项未修，下一轮不转 APPROVE。

## 2. B1–B8 逐条核验

| ID | 判定 | 证据与问题 |
|---|---|---|
| **B1** 归档权威 | **部分关闭（技术关闭、业务未关闭）** | 架构 `:140` 与 Spec `:485` 均明确“DB 归档不作为 Bronze 回填源、不设 `archive_fidelity`”，原矛盾已消除。但 Spec `:487` 新增 `pre_bronze_gap`：Archive 启动晚于 Kafka retention 时“Bronze 历史从启动时刻开始”，由业务签字接受。这不是回填，但等于**永久承认历史缺口**；架构 `:142` 用的是 `bronze_gap`，两份文档术语/接受流程不一致。若业务不签，Bronze 不能称“长期权威”。 |
| **B2** token 查询 | **部分关闭** | token 在线查询已删除：架构 `:196-201`、Spec `:190-192,395` 均改为 `vehicleRef{scheme:LEGACY_PLATE}`，响应 `plateMasked`。但路径契约不一致：架构 `:198` 是 `/api/v1/portal/vehicles/{vehicleRef}/trajectory`（path 参数），Spec `:174` 是 `/api/v1/portal/vehicles/trajectory`（body `vehicleRef`）。按“逐字一致”要求，这是阻断。 |
| **B3** Auth 依赖 | **部分关闭** | UUM/JWKS 契约已细化（架构 `:187-194`、Spec `:271-285`）。但存在自相矛盾：两边都写“fail-closed，禁止用上次成功放行；只允许明确标记的 30s 本地缓存”（架构 `:192`、Spec `:284`）——30s 本地缓存本质就是上次成功值。且 UUM 接口仍是“建议路由”，O-02 明确“现有 UUM 是否有同形接口待确认”（Spec `:774`）。 |
| **B4** 导出身份 | **部分关闭** | 文本已统一为“Backend 审批唯一入口、API 用户 JWT+审批执行”（架构 `:211-218`、Spec `:608-623`）。但 `approvalId` 只被描述为绑定字段（架构 `:215`、Spec `:610`），**没有 API 如何验真 approvalId 的契约**：API 调 Backend 校验？验签 token？查审批表？若只收字符串，用户 JWT + 任意 `approvalId` 即可绕过。另 `export-approval` 现状 false（`FeatureSwitchService.java:83`），`ExportRequest.java:34` 仍自述“backend 已校验，api 仅记录”，与“API 强制审批”冲突。 |
| **B5** `dws_*` 边界 | **部分关闭** | M5/M5-B 边界已写清（架构 `:241-247`、Spec `:556-570`），`LEGACY_DB=0` 只约束车辆域。但 `dws-worker` 是新增组件，架构部署清单 `:267-270` 只有 scheduler/metrics-materializer/export-worker，**没有 dws-worker**；Spec `:640` 只说 `DwsEtlService` 迁到 Backend 离线 ETL，无仓库/Owner/SLA/部署单元。 |
| **B6** 调度/物化 HA | **部分关闭** | 语义已给出：2 副本、leader、30s 租约、10s 续租、≤60s 切换、`leader_epoch` fencing（架构 `:272-278`、Spec `:645-650`）。但架构 `:274` 明确选 **DB `pg_try_advisory_lock`**，Spec `:646` 写“DB advisory lock **或 Redis 锁**”；按“逐字一致”不成立。架构 `:275` 只给 `leader_epoch(lock_name, epoch)` 列名与 `<lock_key>` 占位，无完整 DDL、锁 key、Owner/迁移方案，只有 MVE。 |
| **B7** Bronze 键 | **未完全关闭（文本自相矛盾）** | 架构 §1 总结 `:23` 写“完全重复**不写新行**，只计 `bronze_duplicate_total` 并写 `ingest_audit`”；架构 §7.3 `:158` 与 Spec `:463` 却写“**仍写一行**，标 `is_duplicate=true`、`duplicate_of`”。同一总结还写 `SOURCE_VERSION_UNKNOWN`，正文/ Spec 写 `UNORDERED`。两处直接冲突；且 Spec 的 Bronze schema `:427-453` **没有 `ingest_audit` 表**。`payload_hash` 的 JCS golden 已复核正确（`{"a":1,"b":"x"}` 的 SHA-256 与 Spec `:465` 一致）。 |
| **B8** ES 门禁 | **文本关闭、实现未关闭** | 命令是真实的：`TrafficAdminV3Controller.java:70,88,111,123,218,259,291` 存在 bootstrap/status/readiness/activate/backfill/reconcile/outbox relay。架构 `:286-302` 与 Spec `:652-680` 的命令、Owner、预算、回退基本一致。但 `REBUILD` 版本域未实现：现有回灌走 `EsBackfillService.java:120` → `EsBulkIndexer` 的 `IndexRequest`（`:93,157`）不带外部版本，仍是“内部版本 1”；“同索引 max+1 / REBUILD 域”只是文本。`payloadHash` 对账也未实现，当前仍 count-only（`TrafficReconciliationService.java:305-338`）。 |

## 3. 架构与 Spec 一致性核验

| 项 | 架构 | Spec | 判定 |
|---|---|---|---|
| B1 回填 | `:140` 禁止；`:142` `bronze_gap` | `:485` 禁止；`:487` `pre_bronze_gap` | **术语/验收不一致**；技术决定一致 |
| B2 轨迹端点 | `:198` path `{vehicleRef}` | `:174` body `vehicleRef` | **阻断** |
| B3 fail-closed | `:192` fail-closed + 30s 本地缓存 | `:284` 同文 | **自相矛盾** |
| B4 审批 | `:215` approvalId 绑定 | `:610` API 只接受 approvalId | **缺验真契约** |
| B5 dws-worker | `:244` 有；`:267-270` 部署清单无 | `:640` 只有“Backend 离线 ETL” | **组件未落地** |
| B6 选主 | `:274` DB advisory lock | `:646` DB 或 Redis 锁 | **不逐字一致** |
| B7 重复语义 | `:23` 不写新行 vs `:158` 仍写一行 | `:463` 仍写一行 | **架构内部矛盾** |
| B8 版本域 | `:300` 三域/REBUILD | `:670-673` 同 | 文本一致，实现未落地 |

## 4. 不可实现契约/骨架核验

- **token 查询**已从 API 契约移除；`vehicleRef` 是唯一在线路径（Spec `:190-192,227,395`）。但架构/ Spec 端点形状不同（§2 B2），实现者无法同时满足。
- **导出身份**：唯一入口的设计成立，但 `approvalId` 验真缺失；`export_task`（Spec `:620`）只有字段清单，无 DDL/Owner；V3 现状仍是内存任务、本地临时文件（`ExportTask.java:12`；`application.yml:371-375`）。因此“导出身份唯一”只是文本。
- **UUM**：接口契约可读，但现有 UUM 未验证；O-02 未关闭（Spec `:774`）。“可落地”依赖 UUM Owner 确认，当前只能按 fail-closed 占位。
- **ES 命令**：路由与参数真实（`TrafficAdminV3Controller.java:218-270`），命令可执行；但 `REBUILD` 域、版本从 `max+1` 起、`payloadHash` 对账未实现，B8 只能算 Runbook 文本关闭。
- **452/Metric Registry 仍是骨架**：Spec `:41` 自述“452 行矩阵、10 端点完整 OpenAPI/示例、`metric-page-inventory.csv`、`metric-fixtures.csv` 仍需落盘”；§3/§4/§8 只有模板和起始集（`:81-109,123-211,499-516`）。未落盘前 C-P0-5/6 不关闭。

## 5. 阻断项（6 条）

| ID | 阻断 | 证据 | 关闭标准 |
|---|---|---|---|
| **R3-1** | B7 重复语义自相矛盾，Bronze 行数/`ingest_audit` 不可实现 | 架构 `:23` vs `:158`；Spec `:463`；Spec schema `:427-453` 无 `ingest_audit` | 统一为“仍写一行 + is_duplicate”，删除/新增 `ingest_audit` 并给 DDL；MVE-1 行数一致 |
| **R3-2** | B2 轨迹端点 path/body 不一致 | 架构 `:198`；Spec `:174` | 二选一（建议 body `vehicleRef`），两份文档逐字一致；MVE-2 按同一路径通过 |
| **R3-3** | B3 fail-closed 与 30s 本地缓存矛盾；UUM 未证 | 架构 `:192`；Spec `:284,774` | 明确“无缓存 fail-closed”或“30s stale 允许但标 `AUTHZ_STALE`+不超 30s”；UUM 接口 Owner 签字 |
| **R3-4** | B4 `approvalId` 无验真契约；API 可能只记录 | 架构 `:215`；Spec `:610,619`；`ExportRequest.java:34` | 定义 API→Backend 校验（签名 approval token 或 introspection API），无有效 approvalId 必须 403；MVE-3 |
| **R3-5** | B5 `dws-worker` 未进入部署/ Owner；B6 选主 DB vs Redis 不一致 | 架构 `:267-270` 无 dws-worker；`:274` DB lock；Spec `:646` DB/Redis | `dws-worker` 入部署清单与 Owner；选主二选一并给 `leader_epoch` DDL；MVE-5 |
| **R3-6** | B1 `pre_bronze_gap` 是永久历史缺口的业务接受，未签则 Bronze 不可称权威 | Spec `:487`；架构 `:142` | 业务 Owner 签字接受 gap 范围，或明确“Bronze 只从某日起”；否则不得启用 Bronze 权威 |

> B8 不单列为阻断：命令真实、文本一致；但 `REBUILD`/`payloadHash` 落盘属于“实施前产物”，见 §7。

## 6. 投票与条件

- **架构 v0.2.1：CONDITIONAL。** 条件：R3-1（B7 文本）、R3-2（B2 路径）、R3-3（B3 缓存）、R3-5（B5/B6 部署与锁）、R3-6（B1 业务签字）关闭。
- **Spec v0.2.1：CONDITIONAL。** 条件：R3-1/2/3/4 关闭，且 452 矩阵、10 端点完整 OpenAPI（含示例）、`metric-page-inventory.csv`、`metric-fixtures.csv`、`export_task` DDL 落盘；B8 的 `REBUILD` 域与 `payloadHash` 对账有实现证据。
- 两份文档未达到 APPROVE：B1–B8 仍有 6 条阻断/不一致；若 Round 4 前只修文本而未做 MVE，仍只能 CONDITIONAL。

## 7. MVE（至少 6 个）

| MVE | 验证 | 判定 |
|---|---|---|
| MVE-1 | `pre_bronze_gap`：Archive 在 Kafka retention 之后启动；检查 Bronze 从启动时刻开始、gap 清单存在；业务签字 | 无签字/仍宣称完整历史=失败 |
| MVE-2 | `vehicleRef` 路径：HMAC token → 400/422；legacy `vehicleRef` → 200；响应 `plateMasked`；分别按架构 path 与 Spec body 调用 | 任一路径 404/不一致=失败 |
| MVE-3 | 导出审批：共享 token full → 403；用户 JWT 无 approvalId → 403；有效 approvalId → 200；重启任务可恢复 | 任意一步可绕过=失败 |
| MVE-4 | `dws_*` 边界：关闭 API stats/etl 与 Backend legacy；跑目标页，列出 M5 与 M5-B 失败页 | 车辆域与本地业务域混淆=失败 |
| MVE-5 | leader/fencing：2 副本 24h；`kill -9` leader；旧 leader 恢复后写 ES/DWS 被拒；≤60s 接管 | 有重复写/旧 leader 写成功=失败 |
| MVE-6 | Bronze 键：INSERT×3、INSERT+UPDATE、空版本不同 payload、DELETE；核对行数、`is_duplicate`、`ingest_audit` | 与 §7.2.2 不一致=失败 |
| MVE-7 | ES 重建：回灌后回放旧 `sourceSeq`；`REBUILD` 域不得覆盖新内容/不全 409；`payloadHash` 抽样发现内容漂移 | 覆盖/全 409/count-only 未发现=失败 |

## 8. 实施前必须完成的产物

1. `ingest_audit` DDL、`leader_epoch` DDL、`export_task` DDL、`dws-worker` 部署清单与 Owner。
2. 452 行矩阵 CSV、10 端点完整 OpenAPI（examples/additionalProperties/错误样例）、`metric-page-inventory.csv`、`metric-fixtures.csv`。
3. B8 的 `REBUILD` 版本域代码（回灌写新索引/别名）与 `payloadHash` 对账实现，不能只写在 Runbook。
4. B1 `pre_bronze_gap` 业务签字、B3 UUM 接口签字、B4 审批接口签字。

**结论**：v0.2.1 已把 v0.2 的“二选一”收敛为决定，但文本一致性仍不足以直接实施；B7 的自相矛盾、B2 的路径不一致、B3 的 fail-closed 矛盾、B4 的 approvalId 验真、B5/B6 的组件/锁不一致、B1 的业务 gap 签字是当前 6 个阻断。关闭后仍只能 CONDITIONAL 进入 M1，不能视为生产可实施。
