# 05. 架构决策记录（ADR）、风险与待决事项（v1.0）

> **谱系声明（v1.3）**：本文属 2026-12-10 的 `spec` 谱系（v1.0-spec），仅作为接口矩阵、契约与工具链的来源保留。架构、保留期、容量与成本口径**一律以 [v1.3 基线](../README.md) 与 [v1.0/](../v1.0/00-README.md) 为准**；本文架构结论不再维护。


- 版本：v1.0（替代 v0.1）
- 日期：2026-12-11
- 状态：**决策基线**。标注“采纳”的条目为设计基线，变更需新 ADR；标注“待现场验证”的条目**不改变设计方向**，只影响上线门禁。
- 关联：[08 缺陷修复决策记录](./08-对抗审核缺陷修复决策记录.md)（逐条对应审核发现）

---

## 1. 状态说明

| 状态 | 含义 |
|---|---|
| 采纳 | 已决策，进入设计与实现；变更需新 ADR |
| 采纳（条件） | 方向已定，但需现场能力/业务签字才能启用对应能力 |
| 待现场验证 | 目标环境能力未证明；未通过则走已定义的 fallback，不阻塞架构 |
| 待业务决策 | 业务语义/口径歧义；未签字前不切换相关口径 |
| 拒绝 | 不采用，记录原因 |

---

## 2. ADR 清单

> 本表只覆盖 **ADR-001～022**（本文件 §3 有详情）。全仓 **69 条** ADR 的完整索引——
> 包括散在 `v1.0/01-概要设计.md`、`v1.0/11-架构复核与决策记录.md`、
> `v1.0/15-工程决策记录.md`、`reviews/v1.3-audit/02-决策记录.md`、
> `reviews/v1.4-dialect/02-决策记录.md` 里的 023–069——见
> [`../ADR索引.md`](../ADR索引.md)（自动生成，门禁校验无断链）。

| ADR | 主题 | 决定 | 状态 |
|---|---|---|---|
| 001 | 系统职责边界 | Portal 展示/管理，Backend 管理端/编排，API 车辆事实唯一入口，湖仓历史/分析 | 采纳 |
| 002 | 权威模型 | 按域权威矩阵；在线热窗口 + 湖仓历史权威；单对象单写入者 | 采纳 |
| 003 | 表格式 | Iceberg v2 + Parquet + zstd；v1 不引入 Paimon | 采纳 |
| 004 | 在线分析服务层 | StarRocks 承接 90d 明细 + 全量 Gold；Trino 仅分析 | 采纳 |
| 005 | 检索分层 | ES 仅 90d 模糊/多条件；历史检索异步 | 采纳 |
| 006 | 归档权威 | Bronze 由独立 Archive 写入，权威自 `bronze_start_at`；禁止 DB 回填 | 采纳 |
| 007 | 车牌双键 | 在线 `plateGroupKey`/`cid` 不变；湖仓 `plateToken` 独立 | 采纳 |
| 008 | 修订与删除 | 独立 `traffic.revision.v1`；在线 append-only | 采纳 |
| 009 | 身份桥 | UUM → BFF RS256 JWT → API JWKS；fail-closed | 采纳（条件） |
| 010 | 导出审批 | `approvalToken` + Backend introspection；共享 token 不导出 | 采纳（条件） |
| 011 | 调度选主 | DB advisory lock + `leader_epoch` fencing | 采纳 |
| 012 | 实现权威 | Java `pro-business-api`/RuoYi 为唯一生产实现；多语言 parity-only | 采纳 |
| 013 | 门户契约 | 旧 bigscreen body 冻结，元数据走 Header；新能力 `/portal/*` | 采纳 |
| 014 | Gold 与 `dws_*` 边界 | 车辆指标入湖仓；逃费/稽核/收入/预警留 Backend（M5-B） | 采纳 |
| 015 | Kafka 分层存储 | 本地 48h + 远端 30d；96 分区；单原始主题 | 采纳（条件） |
| 016 | 图片对象存储 | OBS 内容寻址 + 生命周期 + 元数据入湖 + 签名 URL | 采纳 |
| 017 | 轨迹身份 | 湖仓用 `trajectoryId`；`cid` 仅在线兼容键 | 采纳 |
| 018 | 一致性与对账 | 最终一致 + 三路对账 + `payloadHash` 抽样；未知差异=失败 | 采纳 |
| 019 | 多租户与数据范围 | `tenant=jx`；org scope 服务端计算 + 求交 | 采纳 |
| 020 | 降级阶梯 | L0–L5；不得伪装空结果 | 采纳 |
| 021 | 数据保留 | 默认值 + 业务签字；图片保留类 | 采纳（条件） |
| 022 | 时间/坐标 | UTC 事实时间；WGS84 规范坐标；单次转换 | 采纳 |

---

## 3. ADR 详情

### ADR-001 系统职责边界

**背景**：三个仓库 + 新增湖仓，职责容易互相渗透（Portal 直读 Redis、Backend 消费 Kafka 写事实、API 承担 ETL）。

**决定**：

| 系统 | 拥有 | 禁止 |
|---|---|---|
| Portal | 门户/大屏/布局/分组/菜单/收藏、视频与业务管理入口 | 直连任何存储；保存全省流水副本 |
| Backend | 管理端用户/角色/权限、业务配置/编排、本地业务库（逃费/稽核/收入/预警）、审批流 | 消费车辆事实 Kafka、写 ODS/轨迹/车辆 ES、维护事实分区 |
| API | 在线流水/轨迹/ODS、GaussDB/ES/Redis、导出、Portal 指标 API | 直连 Iceberg/Trino；向前端暴露 DB；运行 Backend ETL |
| 湖仓 | Kafka 归档、Bronze/Silver/Gold、重算、跨主题分析 | 在线 OLTP；被 Portal/Backend 直连 |

**后果**：需要 OpenAPI、DTO 兼容测试、多仓发布矩阵；收益是独立发布与故障隔离。

**替代方案**：合并仓库/共享数据库 → 拒绝（耦合、发布风险、数据平台故障直接影响页面）。

---

### ADR-002 权威模型：热窗口 OLTP + 湖仓历史权威

**背景**：v0.1 写“GaussDB 是在线 SoR”，但在 1 亿条/日下，3 年 365 亿条流水全部留在 OLTP 库不可行（索引写放大、备份窗口、扩容成本）。同时“SoR”若含糊，会出现多写入者。

**决定**：

1. **按域登记权威**（01 §5）：原始事件历史权威 = Bronze；在线服务权威 = GaussDB 热窗口；收费交易权威 = 源系统；指标权威 = Gold；逃费/稽核 = Backend 本地库。
2. 在线热窗口：抓拍 7 天、收费/轨迹 90 天（可配置）；超出路由 StarRocks/Iceberg。
3. 同一对象同一时刻只有一个写入者；跨系统通过事件/对账收敛，不共享写权限。

**后果**：

- “查询 3 年前某条流水”不再是 OLTP 点查，而是湖仓/异步查询；产品需接受秒级到分钟级差异。
- GaussDB 容量可控（峰值 7 亿行），备份/扩容可行。
- 必须维护权威矩阵与单写入者验证 SQL。

**替代方案**：GaussDB 存 3 年全量 → 拒绝（成本与运维不可控）；全部放湖仓 → 拒绝（在线点查/事务不满足）。

---

### ADR-003 表格式：Iceberg v2，不引入 Paimon

**背景**：需要历史回溯、Schema/分区演进、快照、多引擎；Paimon 在流式 upsert 上有优势。

**决定**：Iceberg v2 + Parquet + zstd；Catalog 用 Iceberg REST + PostgreSQL 元数据（HA）。Bronze append-only；Silver 需更新的表用 MoR + 定期 rewrite；Gold 由 StarRocks 承担在线服务。

**不采用 Paimon 的理由**：

- Gold 在线服务由 StarRocks 主键表覆盖，Paimon 的流式更新优势被替代；
- 双格式需要两套 Catalog/compaction/权限，治理成本 > 收益。

**重新评估触发条件**（任一）：

1. Silver MoR 删除文件导致读放大 >3×，且 compaction 持续追不上；
2. 需要分钟级主键更新宽表且 StarRocks 导入成为瓶颈；
3. 社区/企业版对 Paimon 的支持成为硬性要求。

**验证门禁**：Flink/Spark/Trino/StarRocks × Iceberg 的写入语义、schema/partition evolution、delete file 读取、Catalog HA 全部 POC 通过。

---

### ADR-004 在线分析服务层：StarRocks

**背景**：大屏 300 QPS + 90 天明细列表/聚合，GaussDB 索引膨胀、ES 存储昂贵、Trino 延迟不可接受。

**决定**：StarRocks 作为在线分析服务层：

- 保存 90 天瘦身 Silver（可查询明细）+ 全量 Gold；
- 主键模型支持维度更新；Bitmap 支持精确去重；MV 加速固定指标；
- 通过 External Catalog 查 Iceberg 做冷查询，不复制全量历史；
- 由 `metrics-materializer` **单写入者**写入，leader + fencing。

**后果**：多一套集群与运维；必须保证“可重建”（从 Gold/Iceberg 重建），不作为事实源。

**替代方案**：Doris（能力接近，若企业标准已选 Doris 可替换，架构不变）；ClickHouse（更新/Join/湖仓弱）→ 拒绝。

---

### ADR-005 检索分层：ES 仅 90 天

**背景**：v0.1 让 ES 承担“宽时间范围检索”，但 1 亿条/日 × 90 天 = 90 亿文档，ngram 索引不可承受；3 年更不可能。

**决定**：

| 范围 | 路径 |
|---|---|
| ≤90d 模糊/多条件 | ES（仅车牌 ngram，`_source` 精简） |
| ≤90d 精确/前缀/组合 | StarRocks（前缀索引/倒排可选） |
| >90d 精确 | StarRocks/Iceberg 分区裁剪 |
| >90d 模糊 | **异步任务**（Trino 扫描 + 结果落 OSS） |

**后果**：产品需接受“历史模糊检索是异步的”；ES 索引可重建，保留 90 天，ILM 必须挂载。

**验证**：ES 90 天容量/查询 P95/重建时间；`REBUILD` 版本域与 `payloadHash` 对账。

---

### ADR-006 归档权威：Bronze + 禁止 DB 回填

**背景**：`ods_raw_event_archive` 与 ODS 同事务、`event_id` 单主键 + `DO NOTHING`、DELETE 被解析器拒绝、无版本/哈希/分区/保留、`plate_raw` 明文。它不能作为 Bronze 权威。

**决定**：

1. Bronze 只由独立 Archive Consumer 写入；append-only；每次投递一行；`ingest_id` 物理键。
2. 权威自 `bronze_start_at` 起；启动晚于 Kafka retention 时生成 `pre_bronze_gap`，按 topic/partition 记 offset 区间，业务 Owner 签字。
3. **v1 禁止 DB 回填**；`ods_raw_event_archive` 降级为在线排查副本，必须加 TTL 与脱敏。
4. 对账：Kafka ↔ Bronze 按 offset/eventId/payloadHash；DB 归档只作旁路核验。

**后果**：Bronze 不承诺“完整历史”，只承诺“自起点起权威”；缺口需业务接受。

**替代方案**：DB 归档回填 → 拒绝（丢 UPDATE/DELETE、无版本、明文、无分区）。

---

### ADR-007 车牌双键

**背景**：现有 `plateKey` 是规范化车牌，`cid=md5(plateKey|firstPointUuid)` 进入 ES `_id`、Redis key、轨迹去重。直接改 HMAC 会导致历史轨迹断层、“同一辆车变两辆车”。

**决定**：

| 键 | 范围 | 说明 |
|---|---|---|
| `plateGroupKey` | 在线 | 现有语义不变 |
| `plateToken` | 仅湖仓 | `HMAC-SHA-256(KMS keyVersion, plateGroupKey)` |

- 不回写 `cid`；不建 token 反查库；在线 API 不接受/不返回 token。
- 密钥轮换带版本，双写一个保留周期；Gold 重算后停旧版本。

**后果**：湖仓与在线通过 `cid`/`eventId` 关联，不通过 token；跨主题分析用 token。

---

### ADR-008 修订与删除

**背景**：在线解析器 `UPDATE` 只打标去重（保留首版），`DELETE` 直接拒绝；若按 v0.1 直接改在线行为，会改变 `cid`/轨迹/ES/Outbox。

**决定**：

1. 在线保持 append-only，`DELETE` 继续拒绝。
2. 修订写 `traffic.revision.v1`，含 before/after/operator/reason/sourceVersion。
3. 湖仓 Silver 按 `sourceVersion` 收敛，DELETE 生成 tombstone；Gold 重算受影响分区。
4. 在线是否应用修订由 `traffic.revision.apply-online` 控制，默认 false。

**后果**：需要业务系统接入修订流；稽核/人工纠错有正式通道。

---

### ADR-009 身份桥与 fail-closed

**背景**：API 只有 `X-Internal-Token`；`/base/**` 无用户鉴权；Portal 用 UUM 单机构 `PermissionDto`；新 `/portal/**` 若不上鉴权将越权。

**决定**：

```text
UUM opaque token → BFF 校验 → UUM 全量 org-scopes → 签 RS256 JWT（exp≤300s）→ API JWKS 验签 → org scope 求交
```

- BFF 只缓存 UUM **成功**响应 30s；UUM 不可用即使缓存未过期也 503。
- `orgScopes=[]` → 403；`orgCodes` 越界 → 403。
- JWKS：RS256、90 天轮换、7 天重叠、±30s 时钟偏差、`jti` denylist。
- 保护范围：`/base/**`、`/api/v1/portal/**`、`/api/v1/large/**`、导出。

**条件**：UUM 全量机构接口需 Owner 确认/实现；未确认前按“接口不存在”fail-closed。

**替代方案**：在 Portal 侧过滤 → 拒绝（数据权限留在消费端，违反原则）。

---

### ADR-010 导出审批

**决定**：

- Backend 是审批唯一入口，签 `approvalToken`（RS256，`exp≤600s`，claims：`iss/aud/sub/approvalId/orgScopes/mode/type/timeRange/fields/jti`）。
- API 验签 + 调 `POST /api/backend/v1/approvals/{approvalId}/verify`（mTLS）校验状态与绑定。
- 无 token/approvalId → 403；introspection 不可用 → 503，不得放行。
- 共享 `X-Internal-Token` 只能运维重跑已存在任务，不能新建/下载用户导出。
- `export-approval` 默认 false；未置 true 前 full 模式不得开放。

**后果**：多一次服务调用（P95 +30ms），换可审计的审批链。

---

### ADR-011 调度选主

**背景**：API 有 27 个无锁 `@Scheduled`，多实例会重复物化/重复导出。

**决定**：

- 拆分 `car-monit-scheduler`、`metrics-materializer`、`dws-worker` 三个部署单元。
- 选主只用 **DB advisory lock**（`pg_try_advisory_lock`），不用 Redis 锁。
- `leader_epoch(lock_name, epoch, owner_id, lease_until, updated_at)`；30s 租约、10s 续租、≤60s 切换。
- 写操作带 `epoch`，写入端校验 `epoch>=current AND lease_until>now()`；旧 leader 只读。

**验证**：2 副本 24h、`kill -9` leader、≤60s 接管、旧 leader 0 写、无重复物化。

---

### ADR-012 实现权威与多语言

**背景**：API/Backend 各有 6～7 种语言移植，均可提供相似路由，组织上无法保证“唯一入口”。

**决定**：

- Java `pro-business-api` 与 RuoYi Backend 为**唯一生产实现**。
- 其他语言为行为兼容移植/实验，**默认不部署为生产入口**。
- 新路由先在权威实现定义 OpenAPI，再在各语言 parity；CI 对比路由/字段/错误码。
- `behavior-spec` 为语言无关基准；未通过 parity 不得发布。

**后果**：多语言仓库保留但降级为验证资产；需要 CI 路由清单比对。

---

### ADR-013 门户契约冻结

**决定**：

- `/api/v1/bigscreen/stats/*` body 完全不变；元数据只走 Header（`X-Data-Source/As-Of/Age-Ms/Degrade/Cache/Metric-Version`）。
- 新能力只进 `/api/v1/portal/*`；body 变更需 v2 + DTO 双版本 + ADR。
- 冻结清单在附录 A 标 `KEEP` 并记录 owner/复核日期。

**理由**：Backend 直接反序列化裸 `List/VO`，改 body 会破坏现网。

---

### ADR-014 Gold 与 `dws_*` 边界

**背景**：`dws_escape_daily/dws_income_daily/dws_warning_section_daily` 源 MySQL 业务表（`car_except_record` 等），不是 8 类车辆流水；`DwsEtlService` 在 API 进程内读 MySQL，与网络策略矛盾。

**决定**：

- 车辆指标（门架/站/省界/服务区/事件/设备）→ Iceberg Gold + StarRocks + API。
- 逃费/稽核/收入/预警 → **Backend 本地业务域**（MySQL + `dws_*`），`DwsEtlService` 迁出 API 到 `dws-worker`。
- `M5` 只约束车辆域；`M5-B` 单列，`X-Data-Source=BACKEND_LEGACY_DB` 是预期值。
- 若业务要求统一分析，另立 ADR（MySQL CDC → DWD → Gold），在此之前不得宣称 Gold 已覆盖。

---

### ADR-015 Kafka 分层存储

**决定**：

- 单原始主题 `traffic.raw.v1`（沿用 `device-raw-data` 作为兼容别名），96 分区，RF3，key=`plateGroupKey`。
- 本地 48h + 远端 30d（分层存储）；`retention ≥ 最大停机 4h + 追平 2h`。
- 新增 `traffic.revision.v1`、`traffic.image.meta.v1`；DLQ 沿用 `trail-invalid-dlq`。
- 命名规则：新主题 `traffic.<domain>.v<major>`；旧名冻结不改。

**条件**：目标 Kafka 发行版需支持分层存储；不支持则本地 72h + 缺口签字（ADR-006）。

---

### ADR-016 图片对象存储

**决定**：见 [06](./06-湖仓存储与图片对象方案.md)。核心：

- 二进制不入 Kafka/Iceberg/DB；Kafka 只传 `imageId + 元数据 + sha256`。
- 内容寻址 `imageId=img_+base32(sha256)[0:26]`；同内容同键，天然幂等。
- 生命周期：Standard 7d → IA 30d → Archive 180d → Cold → 删除（按保留类）。
- 元数据入 `dwd_vehicle_image` + StarRocks；对外只发签名 URL（TTL 300/600/3600s）。
- 引用计数 + 法务保全 + 删除审计；不公开桶、不全量跨区复制。

---

### ADR-017 轨迹身份

**决定**：

- 湖仓 `trajectoryId = sha256(plateToken|entryStation|entryTime|exitStation|exitTime|UNKNOWN标记)`；修订用 `trajectoryVersion`。
- `cid` 仅在线兼容键，依赖首点到达顺序，**不可作为可重建主键**。
- Silver 保存 `cid` + `cidAlgorithmVersion` 便于回溯。

---

### ADR-018 一致性与对账

**决定**：

- 跨系统最终一致，不承诺全局强一致。
- 三路对账：Kafka↔Bronze（offset 全覆盖 + hash 1%）、Bronze↔Silver（主键集合/行数）、Silver↔Gold（重算）。
- ES：count + `payloadHash` 抽样；版本域 `CDC_LSN/OUTBOX_SEQ/REBUILD` 隔离。
- 差异必须归类；未知差异 = 验收失败。

---

### ADR-019 多租户与数据范围

**决定**：

- `tenant=jx`（江西省平台）；未来地市/路段可作为 org 层级，不新增 tenant。
- org scope 由 UUM 计算；API 只做求交，不信任请求参数。
- 缓存键必须含 `tenant/scopeHash/permVersion`。

---

### ADR-020 降级阶梯

**决定**：L0–L5（01 §9）。任何降级不得返回无 `asOf` 的数字，不得把失败伪装成空结果。前端必须能区分“无数据”和“数据不可用”。

---

### ADR-021 数据保留

**决定（默认值，待签字）**：

| 数据 | 在线 | 湖仓 | 备份 | 说明 |
|---|---|---|---|---|
| 抓拍流水 | 7d | 3y | 30d | 结构化 |
| 收费交易 | 90d | 3y | 90d | 金额权威在源 |
| 轨迹 | 90d | 3y | 30d | 点级事实 |
| Gold 指标 | 全量 | 3y | 90d | 小表 |
| 图片 | 7d 热 | 1y（默认）+5% 3y | 30d | 06 §6 |
| 审计日志 | 1y | 3y | 1y | 安全要求 |
| 导出文件 | 7d | — | — | 签名 URL 过期即删 |

**关闭证据**：业务/法务/安全三方签字文件 + 保留矩阵（附录 G）批准。

---

### ADR-022 时间与坐标

**决定**：

- 事实时间统一 UTC；`businessDate` 按 `Asia/Shanghai`；源无时区按 Registry 配置，不默认 UTC。
- 坐标统一 WGS84；保留源坐标系与原始值；转换只做一次。
- 跨日/跨月/跨年/闰秒有固定测试样本。

---

## 4. 待决事项（OPEN）与关闭条件

> v0.1 的 OPEN 只写“待确认”，没有关闭证据。v1.0 为每项给出**默认决策**、**关闭证据**、**阻断范围**；未关闭时按默认决策执行，不阻塞设计。

| ID | 事项 | 默认决策（未关闭时） | 关闭证据 | 阻断范围 |
|---|---|---|---|---|
| OPEN-001 | Portal 生产版本/配置 | 以 `dev` 快照为基线，标注“待核验” | 生产部署清单 + commit + 配置基线 | 全量切换 |
| OPEN-002 | Redis Key 真实生产者 | 只按白名单读，不假设刷新周期 | Key→生产者→TTL→owner 清单 | 对应缓存替换 |
| OPEN-003 | TrafficFlow/BrainFlowRank 口径 | 作为“旧基线”，不反推原始事件 | 上游 API 血缘/字段/SQL/样本 | 对应 Gold 指标发布 |
| OPEN-004 | 8 类源主键/更新删除能力 | 按 02 §5 表 + Registry | 目标库 DDL + 源系统确认 + 样本 | 原始归档上线 |
| OPEN-005 | 目标库逻辑解码/CDC | 默认 Outbox/增量抽取；CDC 未证不启用 | 能力探测报告 + WAL 容量评估 | CDC 正式启用 |
| OPEN-006 | Catalog/OBS/StarRocks/Trino 版本 | 按 ADR-003/004 选型，版本 POC 后锁 | POC 报告 + HA/备份 + 互操作矩阵 | Silver/Gold 上线 |
| OPEN-007 | `trailtype` 业务口径 | 保留旧字段，新增两字段；旧字段按 `TrailTypePolicy` 映射 | 业务签字 + golden cases | 轨迹字段切换 |
| OPEN-008 | 车牌跨域关联政策 | `plateToken` 仅湖仓、全省统一 key | PII 分类 + HMAC scope 签字 | 湖仓车牌 Silver |
| OPEN-009 | 数据保留期限 | 按 ADR-021 默认值 | 保留矩阵签字（附录 G） | 正式归档长期策略 |
| OPEN-010 | distinct 精度 | ≤90d 精确（Bitmap），>90d 近似并标注 | 指标字典 + 业务接受 | 新旧比对 |
| OPEN-011 | 服务区进出历史 | 只接真实进出事件，不用快照推断 | 历史 API/CDC/设备事件确认 | 服务区历史分析 |
| OPEN-012 | GPS 历史与坐标系 | 只接历史点；无历史则不承诺 | API 文档 + 覆盖 + 坐标系 | 历史位置归档 |
| OPEN-013 | 称重源完整性/图片 | 按现有分页接口抽取，标覆盖率 | 源记录覆盖率 + 媒体 URI | 称重 Silver/Gold |
| OPEN-014 | 指标 freshness | 按 04 §5 分级 | 页面-指标 SLA 矩阵 | 页面切流 |
| OPEN-015 | UUM/SSO/服务身份 | fail-closed：未签则 503 | UUM 契约 + JWKS 托管 + 联调 | 新 API 对外 |
| OPEN-016 | OBS/Trino 灾备 | 多 AZ + 法务子集跨区 | RPO/RTO 演练 | 湖仓生产批准 |
| OPEN-017 | Kafka 分层存储 | 不支持则本地 72h + 缺口签字 | 发行版能力 + 实测 | Bronze 权威范围 |
| OPEN-018 | 图片真实量级/保留 | 按 06 §1 设计口径 | 源统计 + 业务保留要求 | 图片成本与生命周期 |
| OPEN-019 | `dws_*` 迁移/退出 | 一期保留，`M5-B` 单列 | 业务签字 + 退出条件 | Backend 域 |
| OPEN-020 | 多语言部署清单 | 仅 Java 部署 | 部署清单 + parity 门禁 | 路由一致性 |

---

## 5. 风险登记册

| 风险 | 影响 | 缓解 | 级别 |
|---|---|---|---|
| Portal 快照过旧 | 漏模块/字段/调用方 | 生产基线重扫 + 代码冻结点 | 高 |
| 公开仓库明文凭据 | DB/Redis/外部平台被访问 | 立即轮换/撤销/历史清理/Secret Scan | 严重 |
| Redis 被误当历史 | 历史流量/服务区/位置缺失 | 只从源事件入湖；Redis 只做读模型 | 高 |
| 外部统计 API 无血缘 | Gold 成黑盒 | 追溯 source/SQL；不作原始事实 | 高 |
| CDC 不兼容 | 任务失败/WAL 撑爆 | 能力探测 + Outbox/增量 fallback | 高 |
| 轨迹口径冲突 | 完整/跨省统计错误 | 拆两字段 + 业务签字 | 严重 |
| 方向二义性 | 上下行误作进出 | 按来源映射 + golden | 高 |
| ES 当事实源 | 重建丢真相 | SoR 明确；ES 可重建 | 高 |
| 归档影响在线 | OBS 故障反压轨迹 | 独立 consumer/job/资源 | 高 |
| Trino 进大屏 | 扫描拖垮页面 | Gold + StarRocks；Trino 非交互 | 高 |
| PII 泄露 | 合规/审计风险 | HMAC/KMS/字段权限/导出审计/水印 | 严重 |
| 新旧口径不一致 | 大屏争议 | 指标注册表 + 双跑 + 签字 | 高 |
| 图片成本失控 | 预算超支 | 生命周期 + 保留类 + 按需缩略图 | 高 |
| 单写入者失效 | 双写/口径分裂 | 部署约束 + CI/DDL/网络证明 | 高 |
| 容量不足 | 峰值丢数/积压 | 压测 + 扩容触发线 + 降级 | 中 |

---

## 6. 交付物与工作包

| 工作包 | 内容 | 交付物 | 前置 |
|---|---|---|---|
| WP-00 基线治理 | 三仓版本/API/DB/Redis/任务/密钥/网络 | As-Is 清单、轮换证据、Owner 清单 | 立项 |
| WP-01 契约 | Registry、Envelope、双键、修订流、方向/坐标/轨迹 | JSON Schema、样本、golden | WP-00 |
| WP-02 在线治理 | Kafka/Flink/GaussDB/Redis/DLQ 健康与 SLO | Dashboard、Runbook | WP-01 |
| WP-03 湖仓平台 | OBS/Catalog/Iceberg/StarRocks/Trino/Spark | POC、IaC、HA/DR | WP-00/01 |
| WP-04 Bronze | Archive、offset/commit 水位、DLQ/replay | Bronze 表、完整性报告 | WP-03 |
| WP-05 Silver | 8 类事实、维度 SCD2、DQ、回补 | DWD Schema、DQ 报告、lineage | WP-01/04 |
| WP-06 Gold | 指标主题、StarRocks、materializer | Registry、DWS/ADS、重算报告 | WP-05 |
| WP-07 API 产品化 | Portal Metrics、权限、缓存、freshness、导出 | OpenAPI、契约测试、性能报告 | WP-06 |
| WP-08 迁移 | Adapter、Redis 兼容、shadow/灰度/回滚 | 迁移 PR、对比报告、签收 | WP-07 |
| WP-09 验收 | 压测、安全、恢复、审计 | Go-live checklist、变更单、SLO 报告 | WP-00..08 |

---

## 7. 追溯矩阵：证据 → 设计 → 验收

| 证据/现状 | 设计响应 | 验收 |
|---|---|---|
| Portal `TrafficFlowService` 外部统计 | Gold API + 双读 | 同窗口/同组织/同指标对比 |
| `BrainFlowRankClient` | Rank/Trend 主题 | Top-N/排序/变化率 golden |
| `GANTRY_CACHE` 等 | dim + Redis 投影 | Key schema 兼容测试 |
| `LocationPlatformCache` | latest + DWD 历史 | 覆盖率/坐标系/迟到 |
| `IDigitalApi` 称重 | weight adapter | 分页连续性/去重/样本 |
| `VideoServiceImpl` | 视频平台 + 元数据 | URI 权限/可访问/关联 |
| `TrailPipelineJob`/`RawOdsJdbcSink` | 在线保留 + Archive 分离 | OBS down 不影响在线 |
| CDC/Outbox → ES | 版本/幂等/对账 | 重放/乱序/删除/重建 |
| `TrafficApiClient` | 扩展 DTO/scenario | OpenAPI 契约测试 |
| `decisions-v3.md` | 双级缓存/熔断/降级/审批 | 超时/熔断/503/权限/审计 |

---

## 8. 变更记录与签署

### 8.1 变更记录

| 版本 | 日期 | 变更 | 作者 |
|---|---|---|---|
| v0.1 | 2026-12-10 | 初版（01–05） | 架构组 |
| v0.2.2 | 2026-12-10 | 圆桌修订（R3-1～R3-6） | A/B/C 三方 |
| **v1.0** | **2026-12-11** | 量级升级（1,000 万/1 亿）、权威模型、StarRocks、图片方案、身份/导出/调度、452 矩阵、ADR 重写 | 架构组（自行决策，见 08） |

### 8.2 签署

| 角色 | 签署内容 | 状态 |
|---|---|---|
| Portal 技术负责人 | 生产版本、模块边界、Redis Key、页面指标 | 待签 |
| Backend 技术负责人 | 页面/调用方、权限、灰度、`M5-B` | 待签 |
| API/车辆数据负责人 | 事件源、轨迹、SoR、CDC/Outbox | 待签 |
| 湖仓平台负责人 | OBS/Catalog/Iceberg/StarRocks/Trino、容量、灾备 | 待签 |
| DBA/厂商 | 逻辑解码、分区/索引、备份、HA | 待签 |
| 业务指标 Owner | 流量/收费/服务区/事件/设备口径 | 待签 |
| 安全与合规 | 车牌 HMAC、保留期、导出、跨机构、图片 | 待签 |

> 评审结论应记录批准/拒绝/附条件、整改项、责任人、期限和 Git commit。未签署的 OPEN 保持阻断状态。

---

## 9. 参考

- [08 缺陷修复决策记录](./08-对抗审核缺陷修复决策记录.md)
- [01 总体架构](./01-总体架构设计.md)
- [02 数据契约](./02-统一事件模型与湖仓数据契约.md)
- [09 行业对标](./09-行业对标与选型依据.md)
