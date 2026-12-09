# 05. 架构决策记录（ADR）、风险与待决事项

- 版本：v0.1
- 日期：2026-12-10
- 状态：决策提案；标注“采纳”的为本 Spec 设计基线，仍需目标环境/业务批准

## 1. ADR 状态说明

- **采纳（设计基线）**：用于后续详细设计和实现，变更需新 ADR。
- **待验证**：代码/文档已有证据，但目标生产环境能力尚未证明。
- **待业务决策**：存在业务语义歧义，未签字前不得切换相关数据口径。
- **拒绝**：不采用该方案，并记录原因。

## 2. ADR 清单

| ADR | 主题 | 当前决定 | 状态 |
|---|---|---|---|
| ADR-001 | 三仓职责边界 | Portal 展示/管理，Backend 管理端编排，API 唯一在线车辆数据服务，湖仓独立历史资产平台 | 采纳 |
| ADR-002 | 湖仓技术格式 | OBS/S3 + Iceberg V2 + Parquet；Catalog 独立服务 | 待验证 |
| ADR-003 | 原始事件归档 | 独立 Kafka Archive Consumer；与在线 Flink Job 独立故障域和 checkpoint | 采纳 |
| ADR-004 | 外部落库源历史接入 | CDC 优先；不可用时 Outbox 或稳定游标增量抽取 | 待验证 |
| ADR-005 | 在线 SoR | GaussDB 保持在线事实和轨迹服务表职责 | 采纳 |
| ADR-006 | ES 定位 | ES 为可重建查询投影，不是长期唯一事实源 | 采纳 |
| ADR-007 | Redis 定位 | Redis 为实时缓存和门户兼容读模型，不能作为历史事实来源 | 采纳 |
| ADR-008 | 门户数据出口 | 新增 Portal 指标 API/适配器，不让 Portal/Backend 直连湖仓 | 采纳 |
| ADR-009 | 原始视频 | 视频仍留在视频平台/媒体存储；湖仓只存事件元数据和受控媒体 URI | 采纳 |
| ADR-010 | 车牌分析关联 | HMAC + KMS 版本化 key；明文受限和审计 | 待安全/合规批准 |
| ADR-011 | 轨迹完整性语义 | `completionStatus` 与 `routeScope` 分离；旧 `trailtype` 做批准后的兼容映射 | 待业务决策 |
| ADR-012 | 方向语义 | `travelDirection` 与 `passageDirection` 拆分 | 采纳 |
| ADR-013 | 近似统计 | HLL 等近似 distinct 必须显式返回 approximate/accuracy | 待业务确认 |
| ADR-014 | API 迁移方式 | 兼容 API + shadow read + 对账 + 灰度 + 按域回滚 | 采纳 |
| ADR-015 | 跨库一致性 | Outbox/CDC + source version + 独立对账，最终一致，不承诺全局强一致 | 采纳 |
| ADR-016 | Gold 查询方式 | 门户同步请求走物化读模型/API；Trino 面向分析，不作为普通大屏同步查询 | 采纳 |

## 3. ADR 详情

### ADR-001：保持三个业务仓库独立，建立数据平台协作边界

**背景**：Portal 是 Java 多模块业务门户；Backend 是 RuoYi 管理端；API 已含在线流水查询、轨迹、导出和 Flink 链路。三者不是同一个服务，也不应通过共享数据库实现紧耦合。

**决定**：不合并代码库；通过明确 API 契约、统一事件模型、主数据维度和发布版本协作。`car-monit-api` 继续作为在线车辆数据服务入口；Portal 与 Backend 只消费服务。

**后果**：需要维护 OpenAPI、DTO 兼容测试和多仓发布矩阵；收益是独立发布、资源隔离和渐进迁移。

**替代方案**：将 Flink/Kafka/Iceberg 依赖加入 Portal 同一个 Spring Boot 进程；拒绝原因是职责耦合、发布风险和数据平台故障直接影响页面服务。

### ADR-002：采用 Iceberg V2 作为历史开放表格式

**背景**：需要历史回溯、跨主题分析、Schema/Partition 演进、快照时间旅行和多计算引擎访问。

**决定**：目标格式为 Apache Iceberg V2 + Parquet，数据文件存 OBS/S3 兼容对象存储。Catalog 采用 Iceberg REST 或企业认可的 Catalog，需通过平台 POC 选择。

**验证门禁**：确认目标 Flink/Spark/Trino 版本对 Iceberg runtime、catalog auth、commit semantics、schema evolution、partition evolution 和 object store 完整兼容；测试 metadata DB HA、备份、snapshot expiry 和 compaction。

**不采用**：同时引入 Iceberg、Paimon、Hudi 三套格式。首期统一事件历史与分析采用一个格式；若未来需要高频主键更新流，再独立评估 Paimon，不提前引入多格式治理成本。

### ADR-003：在线链路与湖仓归档链路解耦

**决定**：原始 Kafka 事件使用独立 Archive Consumer Group 写 Bronze；在线 Flink Job 继续服务 GaussDB/Redis/DLQ。两个作业具有独立 checkpoint、资源配额、监控和发布。

**原因**：Iceberg/OBS 写入失败不能阻塞在线轨迹服务；在线 Sink 故障也不能让历史归档无证据中断。

**后果**：需独立维护 Kafka retention 与 Archive lag 告警，归档消费者要有可追平容量和 offset 到 Iceberg commit 的对账。

### ADR-004：外部落库表使用 CDC/Outbox/增量抽取分级接入

**决定**：CDC 优先但不假定目标 GaussDB 完整支持 PostgreSQL 逻辑解码；可控写入由事务 Outbox 保障；外部不可改写系统用受控分页增量抽取，并定期全量差异对账。

**阻断条件**：目标 GaussDB 未通过 WAL/logical decoding 探测、复制槽/权限/保留策略验证，不得把 CDC 标记为生产可用。`zdata_trail_fitting` 当前按 `cid` 更新/删除插入且按时间分区，需保留既有 Outbox 机制；不可直接将通用主键 CDC 规则套在轨迹表。

### ADR-005：GaussDB 为在线服务记录源，Iceberg 为长期分析/历史资产

**决定**：API 的在线精确查询、事务写入和轨迹详情继续由 GaussDB 承担；Iceberg 保存原始历史和标准分析数据，可供历史回算和跨主题 SQL。

**理由**：Iceberg 适合大规模追加/分析，不提供在线 OLTP 所需的低延迟事务和点查语义。禁止绕开 API 让 Portal/Backend 直接查询两种存储自行拼接。

### ADR-006：ES 只能作为派生投影

**决定**：ES 供车牌模糊查询、复杂过滤、宽时间范围列表、聚合和展示字段导出；事实更新仍以 GaussDB/原始源为准，ES 可重建。

**一致性**：继续使用 CDC/Outbox、源序列/版本、幂等业务 ID、DLQ、独立 reconciliation；不承诺跨库强一致。重建时禁止旧 backfill 无版本覆盖新事件；不允许 legacy consumer 与 v2 consumer 无写入主权协调地同时写同一索引。

### ADR-007：Redis 只负责短期读模型

**决定**：保留 Portal 当前 Key 结构做兼容 Adapter，但统一数据最终来自主数据维度、Gold 指标、最新位置/状态事件。Redis 丢失可重建，不作为源事实。

**后果**：旧 `CacheUtil` 全量 Hash/List 读取不能扩展到千万级事件；新接口按 Key/分页/版本获取，不用 HGETALL/LRANGE 承担大数据检索。

### ADR-008：新增 Portal 指标 API，不直接暴露湖仓

**决定**：在 car-monit-api 内增加 Portal Metrics Facade，或由 API Gateway 路由到独立 Metrics Service。API 从 Gold/OLAP read model 和在线服务获取数据，返回统一 DTO 和 freshness metadata。

**接口版本**：拟新增 `/api/v1/portal/metrics/*`、`/api/v1/portal/events/search`、`/api/v1/portal/vehicles/{plateKey}/trajectory`。实际落地前提交 OpenAPI 并确认鉴权。

**后果**：避免 Portal 持有 Trino SQL、Iceberg schema 或对象存储凭据；Gold 内部可演进而不破坏页面。

### ADR-009：视频与媒体存储独立

**决定**：保留海康视频平台和现有媒体系统；湖仓存事件类型、时间、摄像机/设施 ID、车辆 token、媒体 URI、媒体哈希/元数据。

**拒绝**：将视频流写入 Kafka 或把图片/视频字节作为 Iceberg 表常规列。

### ADR-010：车牌关联使用 HMAC 保护

**决定**：分析域以 `plateKey` 关联车辆，采用 KMS 管理的 HMAC-SHA-256，包含 keyVersion；明文仅存于严格授权和加密边界。

**待确认**：跨组织关联是否允许统一 token；是否需按租户/管理中心加 scope；密钥轮换、历史重算、依法删除和审计规则由安全/合规决策。

### ADR-011：分开表达轨迹闭合和省域范围

**冲突证据**：`docs/flink/00-架构评审与实现决策.md` 将 trailtype=1 解释为入口/出口证据完整；`car-monit-flink/README.md` 的实现差异表描述基于同省/跨省分类。语义不等价。

**提案**：新增 `completionStatus`（OPEN/ENTRY_ONLY/EXIT_ONLY/COMPLETE/UNKNOWN）和 `routeScope`（WITHIN_PROVINCE/CROSS_PROVINCE/UNKNOWN）。旧 `trailtype` 由业务批准的映射计算，保持旧接口与历史数据兼容。

**阻断**：业务 owner 未签字前，不允许切换 `trailtype`、旧轨迹筛选结果或报表统计口径。

### ADR-012：拆分 travelDirection 与 passageDirection

**决定**：道路行驶方向用 `UP/DOWN/UNKNOWN`；收费站/服务区进出语义用 `ENTRY/EXIT/NONE/UNKNOWN`。按来源注册表解释字段，禁止全局复用原始 `direction`。

### ADR-013：近似指标必须声明精度

**决定**：车辆跨日/跨门架 distinct 如采用 HLL 等近似算法，响应必须带 `approximate=true`、算法/版本和误差目标；需精确统计时保留可重算明细或准确去重表。

**待确认**：各页面哪些数字允许近似、误差阈值、近似与 legacy 对比时的显示文案。

### ADR-014：接口迁移按域双轨和灰度

**决定**：先保持旧 API/Redis，增加新 Adapter，shadow read 只记录差异不展示，之后按组织/页面逐级切流；按域回滚，不做全站一次性切换。

### ADR-015：跨存储最终一致，必须可对账

**决定**：Kafka/Flink/GaussDB/ES/Iceberg 分别用幂等、checkpoint、Outbox/CDC、source version、offset/watermark 和独立 reconciliation；不声明跨系统 exactly-once 强一致。

**验收**：差异必须可分类为迟到、重放、DLQ、删除、修订、维度未命中或系统故障；未知差异为验收失败。

### ADR-016：Trino 不进入普通大屏同步关键路径

**决定**：Trino 用于分析、临时查询和研发/业务探索；大屏固定指标必须经 Gold 物化、读模型和有界 API 查询。

## 4. 未决事项与责任人

以下责任角色为建议，需项目经理填入真实团队和姓名。

| ID | 待决问题 | 当前证据/风险 | 责任角色 | 所需产物 | 阻断范围 |
|---|---|---|---|---|---|
| OPEN-001 | Portal 生产实际版本/配置/数据库 | dev 快照提交于2026-02-06，生产状态未知 | Portal 运维/负责人 | 生产部署清单与配置基线 | 全面切换 |
| OPEN-002 | Portal Redis Key 的真实生产者和刷新周期 | 消费端可识别 Key，但本次代码未完整确认生产者 | Portal 数据负责人 | Key→生产者→TTL→owner 清单 | 对应缓存替换 |
| OPEN-003 | TrafficFlow/BrainFlowRank 汇总服务数据源和口径 | 代码只证明调用，不证明服务内部 source/算法 | 业务指标 owner | API 数据血缘/字段/SQL/样本 | 对应 Gold 指标发布 |
| OPEN-004 | 8类源事件的唯一键和 UPDATE/DELETE 能力 | 当前文档有候选主键，仍需目标库 DDL 和源系统确认 | API/数据接入 owner | 源数据契约表及样本 | 原始归档上线 |
| OPEN-005 | GaussDB logical decoding/CDC 能力 | 不同 GaussDB 版本可能不等价于 PostgreSQL | DBA/平台厂商 | 目标库 CDC capability report | CDC 正式启用 |
| OPEN-006 | Iceberg Catalog 选型和 OBS 产品 | 当前三仓未体现已部署统一湖仓 | 湖仓平台 owner | Catalog/存储 POC + HA/备份设计 | Silver/Gold 上线 |
| OPEN-007 | trailtype 语义 | 入口/出口完整与跨省范围存在冲突 | 车辆业务 owner | 口径签字 + golden cases | 轨迹字段切换 |
| OPEN-008 | 车牌跨域关联政策 | 是否全省统一 plateKey 未批准 | 安全/合规/业务 | PII 分类和 HMAC scope ADR | 湖仓车牌 Silver |
| OPEN-009 | 数据保留期限 | 需要业务、法规、档案和成本共同确认 | 数据治理/法务/业务 owner | 数据保留矩阵 | 正式归档长期策略 |
| OPEN-010 | 各大屏指标 distinct 精度 | Backend 存在跨日近似 distinct 的说明 | 指标 owner | 指标字典/精确性声明 | 新旧数据比对 |
| OPEN-011 | 服务区真实进出场历史来源 | Portal Redis 服务区车辆是状态/缓存模型 | 服务区系统 owner | 历史 API/CDC/设备事件确认 | 服务区历史分析 |
| OPEN-012 | GPS 历史定位接口与坐标系 | Portal cache 只可确认 latest/old fields | 位置平台 owner | API 文档、历史覆盖、坐标系 | 历史位置归档 |
| OPEN-013 | 称重数据源是否完整和图片存放 | IDigitalApi 看到按时间分页数据端点，不证明全量历史范围 | 称重业务 owner | 源记录覆盖率、媒体 URI 和回补能力 | 称重 Silver/Gold |
| OPEN-014 | Gold 指标更新频率与页面 freshness | 不同门户页面刷新频率差异 | Portal/运营 owner | 页面-指标 SLA 矩阵 | 页面切流 |
| OPEN-015 | API Gateway/SSO/服务身份 | 具体认证产品和生产拓扑待确认 | 安全/平台 owner | AuthN/AuthZ sequence & key rotation plan | 新 API 对外 |
| OPEN-016 | OBS/Trino 跨 AZ/异地灾备 | 现有仓库不能证明生产存储能力 | 平台运维 | RPO/RTO 和恢复演练 | 湖仓生产批准 |

## 5. 风险登记册

| 风险 | 影响 | 缓解措施 | 当前级别 |
|---|---|---|---|
| Portal 快照过旧 | 可能漏掉生产已新增模块、字段或调用方 | 生产基线重扫，设置代码冻结时间点 | 高 |
| 明文凭据已提交公开仓库 | 数据库/Redis/外部平台被未授权访问 | 立即轮换、撤销、历史清理、Secret Scan | 严重 |
| Redis cache 被误当历史 | 历史流量、服务区车辆、位置会出现无法解释的缺失 | 只从源事件/CDC/API 增量归档，Redis 只读模型化 | 高 |
| 外部统计 API 无原始血缘 | Gold 指标可能只是历史口径黑盒 | 追溯上游 source/SQL/算法；不作为原始事实 | 高 |
| GaussDB CDC 不兼容 | CDC 任务无法工作或 WAL 槽损耗数据库磁盘 | 能力探测、WAL 监控、Outbox/增量抽取 fallback | 高 |
| 轨迹完整性口径冲突 | 车辆完整/跨省统计、报表、筛选结果错误 | 拆 completionStatus/routeScope，业务签字 | 严重 |
| 方向字段二义性 | 将上下行误作入口/出口 | 按 source registry 拆分方向 | 高 |
| ES 作为事实源 | 索引重建/数据修订时可能丢失业务真相 | SoR 明确为 GaussDB/原始源，ES可重建 | 高 |
| 湖仓 Archive 影响在线 Job | OBS 失败引起轨迹链路反压/故障 | 独立 consumer group/job/资源配额 | 高 |
| Trino 被页面同步调用 | 高峰分析扫描拖垮 Portal 页面 | Gold 物化 API；Trino 非交互关键路径 | 高 |
| PII/车牌泄露 | 隐私、合规、审计风险 | HMAC/KMS/字段权限/导出审计/脱敏 | 严重 |
| 新旧指标不同口径 | 大屏数值切换造成业务争议 | metric registry、shadow compare、签字 | 高 |

## 6. 交付物与实施工作包

| 工作包 | 内容 | 交付物 | 前置依赖 |
|---|---|---|---|
| WP-00 基线治理 | 三仓生产版本、API、DB、Redis、任务、密钥和网络盘点 | As-Is inventory、Secret rotation evidence、source owner list | 立项 |
| WP-01 事件契约 | Registry、RawEnvelope、StandardEvent、方向/坐标/车牌/轨迹规则 | JSON Schema、样本、golden tests | WP-00 |
| WP-02 在线链路治理 | Kafka/Flink/GaussDB/Redis/DLQ 健康与指标完善 | online SLO dashboard、故障 Runbook | WP-01 |
| WP-03 湖仓基础平台 | OBS、Catalog、Iceberg、Trino/Spark、权限与备份 | 平台 POC、IaC、HA/DR 报告 | WP-00/01 |
| WP-04 Bronze Archive | Archive consumer、offset/commit watermarks、DLQ/replay | Bronze table、完整性报告、故障恢复证据 | WP-03 |
| WP-05 Silver DWD | 8类事实表、维度 SCD2、DQ、历史回补 | DWD schemas、DQ report、lineage | WP-01/04 |
| WP-06 Gold 指标 | traffic/toll/boundary/service-area/incident/device metrics | metric registry、DWS/ADS、重算报告 | WP-05 |
| WP-07 API 产品化 | Portal metrics API、权限、缓存、freshness、导出 | OpenAPI、契约测试、性能报告 | WP-06 |
| WP-08 Portal/Backend 迁移 | Adapter、Redis compatibility、shadow/gray/rollback | 迁移 PR、接口对比、业务签收 | WP-07 |
| WP-09 生产验收 | 压测、安全、恢复、审计和运营 | go-live checklist、变更单、SLO 报告 | WP-00..08 |

## 7. 追溯矩阵：证据 → 设计 → 验收

| 证据/现状 | 设计响应 | 验收方法 |
|---|---|---|
| Portal `TrafficFlowService` 外部统计 API | Gold metrics API + 过渡期双读 | 同窗口、同组织、同指标对比 |
| Portal `BrainFlowRankClient` | 统一 Rank/Trend 指标主题 | Top-N、排序、变化率 golden tests |
| Portal Redis `GANTRY_CACHE`/`TOLL_CACHE`/`SERVICE_AREA_CACHE` | dim 表 + Redis projection | Redis Key schema compatibility tests |
| Portal `LocationPlatformCache` | latest Redis view + DWD location event history | 历史覆盖率、坐标系和迟到测试 |
| Portal `IDigitalApi` 称重接口 | weight event source adapter | 时间分页连续性、源主键去重和样本核对 |
| Portal `VideoServiceImpl` | 继续视频平台，湖仓只存元数据/事件 | URI 权限、媒体可访问和事件关联测试 |
| API `TrailPipelineJob`/`RawOdsJdbcSink`/`TrailFittingJdbcSink` | 在线 Job 保留，Lake Archive 分离 | 故障注入：OBS down 不影响在线写入 |
| API CDC/Outbox → ES | 延用版本/幂等/对账，明确 ES projection | 重放、乱序、删除、索引重建测试 |
| Backend `TrafficApiClient` | 扩展类型化 Portal Metrics Client | Java DTO 与 OpenAPI contract tests |
| Backend `decisions-v3.md` | 保留双级缓存、熔断、降级、导出审批 | 超时/熔断/503/权限/审计测试 |

## 8. 评审和签署

本 Spec 评审至少需要：

- Portal 技术负责人：确认 Portal 生产版本、模块边界、Redis Key 和页面指标含义。
- Backend 技术负责人：确认 Backend 页面/接口调用方、权限和灰度机制。
- API/车辆数据负责人：确认事件源、轨迹和查询 API、SoR、CDC/Outbox 规则。
- 湖仓平台负责人：确认对象存储、Catalog、Iceberg、Trino/Spark、容量、权限和灾备。
- DBA/厂商：确认目标 GaussDB 的逻辑解码、分区/索引、备份和高可用能力。
- 业务指标 owner：签署各类车辆/收费/流量/服务区/事件指标定义。
- 安全与合规：批准车牌 HMAC、数据保留、导出、跨机构访问和媒体安全。

评审结论应记录批准/拒绝/附条件批准、待整改项、责任人、完成期限和对应 Git commit。未经签署的 OPEN 项仍保持阻断状态。