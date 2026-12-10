# C · v0.2 红队复核

> 环境重置后重建；B1–B8 阻断项与投票沿用复位前版本。

- 对象：`round3/architecture-v0.2.md`、`round3/spec-v0.2.md`
- 输入：`round2/consensus-map.md`、C Round 1/2、Spec v0.1 01–05、`EVIDENCE-INDEX.md`
- 规则：事实给文件:行；建议单列。未修改源码。

## 1. 结论与投票

v0.2 的最大进步是**把“归档不是 Bronze、Backend 不是只读、API 多实例不是默认”写成了三份可验收的决定**，并给出了 As-Is 矩阵、OpenAPI 骨架、Metric Registry、MVE 清单。但它是“可讨论的 v0.2”，不是“可执行的 v0.2”：仍有 4 个 P0 级内部矛盾和 4 个 P1 级不可执行点。

**投票：架构 v0.2 = CONDITIONAL；Spec v0.2 = REJECT（当前契约不可实现，修订后可转 CONDITIONAL）。**

## 2. 架构与 Spec 一致性核验

| # | 矛盾/缺口 | 证据 | 判断 |
|---|---|---|---|
| 1 | **DB 归档能否回填 Bronze，两份草稿相反** | 架构 §4 L2 写“或 DB 归档批量导入”（`architecture-v0.2.md:123`），§5.1 又写“禁止作为 Bronze 回补源”（`:143`）；Spec §7.3 写“现有 DB 归档回填 Bronze：只能标 `archive_fidelity=PARTIAL`”（`spec-v0.2.md:395`） | **P0 矛盾**。C-P0-2 无法关闭：到底允不允许、允许到什么程度、丢数谁签字，没有唯一答案。 |
| 2 | As-Is 矩阵把 `/base/trailtracks` 误记为 `zdata_trail_fitting` 的读者 | 架构 `:60`；实际 `ZdataTrailTracks` 的 `@TableName("zdata_trail_tracks")`（`API/.../domain/ZdataTrailTracks.java:28`），Mapper 读 `zdata_trail_tracks`（`BE/.../ZdataTrailTracksMapper.xml:74,92`）；`zdata_trail_tracks` 未入矩阵 | **P1 事实错误**。矩阵不能签字，C-P0-3 的“所有权矩阵”证据不成立。 |
| 3 | **导出身份策略自相矛盾** | Spec §5.4 仍让 `/api/v1/large/export/**` “保留内部 token+审计”（`:276`）；§9.4 又要求“提交必须绑定用户身份，共享 `X-Internal-Token` 不得代替用户身份”（`:481`）；而 `export-approval` 默认 false（`:454`；`FeatureSwitchService.java:83`） | **P0 矛盾**。要么 API 直连可绕过审批，要么 Backend 导出无法满足 §9.4。 |
| 4 | **轨迹/事件检索用 HMAC token，但在线存储仍是明文键** | Spec 轨迹路径要求 `^hmac:v...`（`:159,209`）、事件检索入参 `plateToken`（`:173`）；但 §6.3 又说在线 `plateKey` 是规范化车牌、`plateToken` 只在新湖仓（`:330`）；ES 实际写 `plate_norm` 明文（`SearchDocumentMapper.java:165-186`），DB `zdata_trail_fitting` 无 token 列（`02-trail-tables.sql:18-39`） | **P0 不可实现**。按 token 查不到在线轨迹；若加反查表，则新增“token↔明文”高价值库，v0.2 未设计。 |
| 5 | 缓存键模板缺 `tenant` | 架构 §6.2 模板含 `{tenant}`（`:198`）；Spec §4.5 模板为 `dbp:{env}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:...`（`:233`），`scopeHash` 只含 org/section/road/facility（`:234`） | **P1 跨租户风险**。两个 tenant 若 orgCode/permVersion 相同会命中同一缓存。 |
| 6 | 请求粒度缺 5 分钟 | Spec `MetricsQuery.grain` 只允许 `HOUR/DAY`（`:166`），但 Gold 有 `dws_gantry_traffic_5m`（`02:226`），`freshnessTier` 也含 `FIVE_MIN`（`:175`） | **P1 契约缺口**。5 分钟大屏/指标无法请求。 |
| 7 | `dws_*` 例外与 M5 退出冲突 | 架构把 `dws_*` 留给 Backend 一期保留（`:219,224-226`）；Spec M5 要求 `X-Data-Source=LEGACY_DB` 为 0（`:474`）；Backend 仍在 `orgCode` 非空时直查本地库（`BE/.../BigScreenStatsService.java:73-79`） | **P1 目标不一致**。要么 M5 只限定“车辆指标域”，要么 `dws_*` 必须迁走；当前不可验收。 |
| 8 | “8 个 P0 已落成契约”与“C-P0-5/6 仍为部分”并列表述 | Spec §0 写“把 8 个 P0 落成可执行契约”（`:11`），§0.1 又标 C-P0-5/6“部分”（`:21-22`） | **P2 表述问题**，但会影响签署判断。 |

**结论**：架构与 Spec 在“归档回填、导出身份、token 查询、dws 例外”四处没有对齐。前两处是阻断性矛盾。

## 3. C-P0-1..8 关闭标准的可执行性

| P0 | 判定 | 缺什么 |
|---|---|---|
| C-P0-1 鉴权 | **部分可执行** | MVE-5 明确；但“BFF 向 UUM 查全部可授权机构”无接口/字段/SLA（Spec `:249`），JWKS 的密钥托管、轮换、吊销、时钟偏差未定义；UUM 不可用时是拒绝还是降级未定。 |
| C-P0-2 归档/Bronze | **部分可执行** | MVE-1/2/4/9 可做；但“三路 `eventId+payloadHash` 100% 可解释”无时间窗、抽样率、数据量与失败阈值（Spec `:504`）；B1 的 DB 归档回填矛盾未解。 |
| C-P0-3 Backend 第二面 | **部分可执行** | 矩阵模板存在；但读者归属错误（§2 #2），且无 Owner 姓名/签字日期；“单写入者证明”没有指定表/索引清单和验证 SQL。 |
| C-P0-4 plateKey/cid | **部分可执行** | “30 天重放 100% 一致”无数据集、车牌抽样、时间窗；token 查询路径不可实现（§2 #4）；`trajectoryId` 公式在入口/出口缺失时的 `UNKNOWN markers` 未定义唯一性。 |
| C-P0-5 452/契约 | **框架可执行，内容未交付** | 模板与 CI 规则清楚（Spec `:63-81`）；但 452 行矩阵、10 端点完整 OpenAPI/示例/错误样例尚未落盘；`grain` 缺 5min。 |
| C-P0-6 指标字典 | **口号多于契约** | 只有 10+ 示例（Spec `:409-424`）；“每个页面展示数字一个 metricId”未给出枚举清单；双跑阈值有表（`:430-439`），但无每个域 3 组固定样本的期望值。 |
| C-P0-7 ES | **部分可执行** | 五步门禁方向正确；但没有 bootstrap/backfill/activate 的具体命令、Owner、时间预算与失败回退命令；版本域只写“不得混用”，未给分配规则。 |
| C-P0-8 可运维性 | **部分可执行** | “2 副本 24h 无重复”可测；但 `car-monit-scheduler`、`metrics-materializer`、`export-worker` 都是新组件，无仓库、Owner、HA/故障切换；导出持久化/审批仍未实现。 |

## 4. 最易失败的假设

1. **“DB 归档只作短期回放，Bronze 从 Kafka 重建”**：Kafka 只有 168h/24h；若 Archive Consumer 停机超过保留期，Bronze 无源可补。Spec 的 MVE-9 只说“应检测丢数并声明”，没有 RPO 接受值和补数来源（`spec-v0.2.md:524`）。
2. **“`dws_*` 一期保留不影响 API 唯一入口”**：Backend 仍可直查本地业务库（`BigScreenStatsService.java:73-79`），Spec M5 又要求 `LEGACY_DB=0`。这是“定义上的例外”，不是可关闭项。
3. **“单一写入者靠部署约束”**：架构把调度、Gold 物化都收成单实例/leader（`:249,238`），只提了 DB advisory lock / 带 fencing token 的 Redis 锁（`:258`），没有选举协议、租约时长、故障切换与旧 leader 隔离验证；单实例仍是新的 SPOF。
4. **“OpenAPI 压缩骨架足够冻结契约”**：10 个端点只有 schema 引用，没有 `examples`、`additionalProperties:false`、nullability、5min grain、旧 partial-plate 查询兼容；按此生成 client 会把错误固化。
5. **“PlateToken 双键不影响 cid”**：对 `cid` 本身成立，但对“按 token 查询在线轨迹/事件”不成立；token 不能直接命中明文 `plate_norm`/`plateKey`，必须新增反查服务或 token 列。
6. **“ES 五步门禁可回退”**：`activate` 后若内容对账失败，回退到 `legacy` 的窗口、索引别名、CDC/Outbox offset 如何处理未量化；五步只是顺序，不是 Runbook。

## 5. 新引入的风险

1. **BFF JWT 成为新单点**：Portal 所有数据请求依赖 BFF 签 token、依赖 UUM 查全量 org、依赖 JWKS 可用；三者任一不可用，页面不可用。且 `permVersion` 来源未定义，权限变更可能不即时失效。
2. **token 反查库是新的高价值目标**：为让 `plateToken` 可查询，必须保存 token↔明文映射；这比现有 `plate_raw` 更集中，v0.2 只写“受控映射”，没有加密、分权、审计、轮换设计。
3. **调度/物化拆分引入两个新 SPOF**：`car-monit-scheduler` 与 `metrics-materializer` 都是单实例/leader；若没有 fencing，旧 leader 恢复后可能双写 ES/DWS。
4. **Bronze 复合键语义不清**：`source_version` 可空、`ingest_id` 唯一，但合并键写 `(event_id, source_version, operation)`（架构 `:157-159`）；空版本重放是“重复”还是“新事件”未定义；Spec 虽写“`payloadHash` 相同视为重复、记录 duplicate 计数”（`spec-v0.2.md:385`），但 append-only 下 duplicate 是否也写一行、`ingest_id` 与合并键谁优先仍未定。
5. **导出“用户身份”与现有共享 token 架构冲突**：v0.2 要求 API 侧审批/身份，但 Backend 仍以 `X-Internal-Token` 调 API；要么改 Backend 身份链，要么 API 允许内部 token 绕过，二者不能同时成立。

## 6. 阻断项（最多 8 条）

| ID | 问题 | 证据/章节 | 为什么阻断 | 关闭标准 |
|---|---|---|---|---|
| **B1** | DB 归档回填 Bronze 的权威矛盾 | 架构 `:123,143`；Spec `:395` | C-P0-2 无唯一结论，Bronze 完整性不可验收 | 一份 ADR 二选一：禁止回填并删 MVE；或允许 `PARTIAL` 并定义 `archive_fidelity`、丢数上限、签字人、MVE |
| **B2** | token 查询路径不可实现 | Spec `:159,173,209,330`；`SearchDocumentMapper.java:165-186`；`02-trail-tables.sql:18-39` | 新轨迹/事件 API 无法按 HMAC 查询；加反查库则引入新 PII 单点 | 定义 token→plate 反查服务（加密/分权/审计）或 ES/DB 增加 token 列与回填；保留 partial-plate 兼容路径；MVE-10 |
| **B3** | Auth 依赖未证：UUM 全量 org + JWKS 生命周期 | Spec `:249-250`；Portal `PermissionDto.java:19-32` | 无法填充 `orgScopes`；空=全量或单 org 都会造成越权/功能缺失 | UUM 接口契约 + SLA/缓存/降级；JWKS 轮换/吊销；5 类越权+UUM down 测试 |
| **B4** | 导出身份/审批矛盾 | Spec `:276,481,454`；`FeatureSwitchService.java:83` | API 直连可绕过审批；或 Backend 导出违反“用户身份” | API 强制用户身份+审批；全字段默认审批；`/large/export/**` 不再仅靠共享 token；MVE-6 |
| **B5** | `dws_*` 例外 vs M5/API 唯一入口 | 架构 `:219,224-226`；Spec `:474`；`BigScreenStatsService.java:73-79` | 无法同时宣称“API 唯一入口”和 M5 退出 | M5 明确只针对车辆指标域；`dws_*` 单列 Owner/退出条件；或迁出 API 进程 |
| **B6** | 新调度/物化单实例 SPOF | 架构 `:238,249-260`；Spec `:486-487` | 调度或物化挂掉，所有任务/Gold 停更；无双写保护 | leader election+fencing、故障切换演练、任务清单/Owner、2 副本+杀 leader 测试 |
| **B7** | Bronze 键/append-only/重复语义不清 | 架构 `:157-160`；Spec `:362-390` | 无法定义唯一性、重复计数与审计；MVE-1 不足以证明 | 明确合并键（含/不含 `ingest_id`）、空 `sourceVersion` 策略、`payloadHash` canonical golden；MVE-1 扩展 |
| **B8** | ES 门禁无命令/版本域 | 架构 `:267-273`；Spec `:491-495` | 无法执行重建与回退，P95/SLO 不可证明 | Runbook 含命令/Owner/回退时间；版本域 ADR；MVE-3/8 与内容对账报告 |

## 7. MVE（至少 6 个）

| MVE | 验证 | 步骤/判定 |
|---|---|---|
| MVE-A | DB 归档是否可回填 | 只保留 `ods_raw_event_archive`（模拟 Kafka 过期），从 DB 回填 Bronze；检查 UPDATE/DELETE/修订是否缺失；输出 `archive_fidelity` 与丢数清单。 |
| MVE-B | token 查询路径 | 取已知车牌的 `plateToken`，调 `/portal/vehicles/{token}/trajectory` 与 `events/search`；无结果即证明缺反查/缺 token 列。 |
| MVE-C | 导出身份 | 共享 `X-Internal-Token` 直调 `/api/v3/export/full` 应 401/403；用户 JWT+审批应 200；重启后任务可恢复、文件有 TTL。 |
| MVE-D | 双写/单写入者 | 同时开 Backend 消费与 API/Flink 写入同名 ODS（`..._addcode`/月分表），并检查 `zdata_trail_fitting` 是否出现第二写入者；查重复行/重复 ES 文档。 |
| MVE-E | 调度 leader | 2 副本跑 24h；杀 leader；检查 ES/DWS/轨迹无重复、任务在 SLA 内接管。 |
| MVE-F | ES 重建 | 回灌后用旧 `sourceSeq` 事件重放；不得覆盖新内容/全部 409；内容抽样一致；再改 ES 非计数字段验证 `payloadHash` 对账。 |
| MVE-G | `dws_*` M5 | 关闭 Backend legacy SQL 与 API `stats-enabled`，跑目标域页面；列出失败页面；证明 M5 范围是否包含逃费/稽核/收入/预警。 |
| MVE-H | Bronze 键 | 同 `eventId` 的 INSERT/UPDATE/重复投递（`sourceVersion` 空/非空）各发 3 次；检查 Bronze 行数、duplicate 计数、Silver 收敛结果符合选定策略。 |

## 8. 投票建议

- **架构 v0.2：CONDITIONAL**。条件：B1 出唯一 ADR；B3 给出 UUM/JWKS 契约；B6 给出 scheduler/materializer 的 leader/fencing 与故障切换；B2/B4 至少在架构层写明“查询用 token 需反查”和“导出用用户身份”。
- **Spec v0.2：REJECT**（当前版本）。理由：B2/B4/B7 使新 API 与导出契约不可实现或可绕过；B5 使 M5 无法定义；B8 使 ES 门禁不可执行。修订 B2/B4/B7/B8 后可转 CONDITIONAL；不建议在 Round 4 直接 APPROVE。
- **不建议**用“文档已写”替代 MVE；v0.2 自己已声明“P0 的设计关闭≠实现关闭”（架构 `:5`），本轮红队同意这一点，并要求 Round 4 只对“可执行契约”投票，不对“意愿”投票。
