# 04. 生产部署、安全、SLO 与验收 Spec

- 版本：v0.1
- 日期：2026-12-10
- 状态：生产部署规格草案；容量、保留期、SLO、密级和目标组件版本需现场确认

## 1. 上线约束

- 本文所有“目标值”均为验收设计目标，不是当前生产服务已达成的承诺。
- 现有 car-monit-flink 生产兼容基线按当前代码/README 核验；`docs/flink/23` 中大版本升级实验结果必须与当前生产版本分开记录。
- 目标 GaussDB 版本和部署形态必须逐项执行 SQL/CDC/分区/索引/列存能力探测；兼容 PostgreSQL 的测试通过不能代替目标版本通过。
- Iceberg/OBS、Trino、Spark 等新增湖仓组件必须独立环境验收，不得直接连生产库做未经审批的 DDL 或全量扫描。
- Portal、Backend、API、Flink、湖仓部署和发布必须有独立变更单、灰度开关、回滚步骤和证据留存。

## 2. 环境与部署拓扑

至少设置 DEV、TEST/PERF、PREPROD、PROD 四个环境；DEV 可简化 HA，TEST/PERF 必须有接近生产的数据结构和资源限制，PREPROD 用于真实身份/网络/密钥/备份演练，PROD 只通过审批发布。

### 2.1 逻辑部署单元

| 部署单元 | 组件 | 推荐部署边界 | HA/扩展策略 |
|---|---|---|---|
| 应用门户域 | digital-brain-portal | 独立应用节点/容器，连接 Portal MySQL 与缓存 | 无状态实例水平扩展；文件/媒体外置 |
| 管理后台域 | car-monit-backend | 独立应用节点/容器，API base URL 配置化 | 无状态实例水平扩展；与 Portal 分开发布 |
| API 数据服务域 | car-monit-api | API 实例、导出 worker、同步/运维 worker 分开部署或独立线程池 | API 多实例；导出队列与查询线程隔离 |
| 在线消息域 | Kafka | 多 Broker/KRaft 或企业 Kafka 集群 | 副本、ISR、配额、跨机架/故障域 |
| 实时计算域 | Flink | JobManager HA、TaskManager 集群；在线 Job 与 Archive Job 分开 | checkpoint/savepoint、资源配额、自动恢复 |
| 在线数据域 | GaussDB、ES、Redis | 与 API 同故障域可控但资源隔离 | DB 主备/多副本按厂商拓扑；ES 多节点；Redis HA |
| 湖仓对象域 | OBS/S3 | 独立桶/前缀、KMS、访问策略、生命周期 | 跨 AZ/区域冗余按平台能力，版本/删除保护 |
| 湖仓元数据域 | Iceberg Catalog + 元数据 DB | 独立服务和元数据库 | 多实例、元数据备份、不可变部署记录 |
| 分析计算域 | Spark、Trino | 独立计算资源池；不与在线 Flink 抢资源 | Trino coordinator/worker、Spark job queue |
| 可观测性域 | Prometheus/Grafana/日志/APM/告警 | 统一监控域 | 监控系统不可依赖业务 Redis 作为唯一状态 |

### 2.2 网络策略

- Portal/Backend 只允许访问 API Gateway、身份服务、必要视频/地图等外部专业 API。
- API 只允许访问 GaussDB、ES、Redis、对象存储下载代理、Kafka 管理/事件发布接口以及内部指标服务。
- Flink 在线 Job 只允许访问 Kafka、GaussDB、Redis、DLQ；Archive Job 只允许访问 Kafka、OBS/S3、Catalog、指标/监控端点。
- Trino/Spark 访问 Lakehouse Catalog/OBS；分析用户不得绕过访问控制直接使用 OBS 长期凭据。
- 数据库、Kafka、ES、Redis、Flink Dashboard、Trino UI、Catalog 管理 API 全部只在内网/专用网络开放。
- 生产服务间调用使用 mTLS 或服务身份令牌；安全组按源身份和端口做最小放行。

## 3. 版本管理与软件物料清单

每次生产发布建立 BOM/SBOM，锁定：JDK、Spring Boot、Flink、Kafka client/broker、Iceberg runtime、Parquet、Catalog、Trino、Spark、GaussDB driver、ES client/server、Redis client/server、OS 镜像、容器 digest、依赖许可证和漏洞扫描结果。

现有代码可读取到 `car-monit-flink/README.md` 记录的 Java 8/Flink 1.17.2 基线，以及 `docs/flink/23` 的 Flink 2.2.1、Kafka 4.4.0、ES 9.5.7、Redis 8.2 等升级实验。生产基线不得从实验文档直接抄版本号；每项升级要核实 connector compatibility、state serializer、savepoint restore、CDC connector、Java 编译目标和 API breakage。

## 4. 容量模型与测量要求

### 4.1 输入数据量

采用三个可调场景，真实计数需从源系统按事件类型、时间段和源主键去重后测量：

| 场景 | 事件/日 | 结构化平均 payload（示例假设） | 估算原始字节/日 | 使用方式 |
|---|---:|---:|---:|---|
| 低 | 500万 | 1KB | 约5GB | 初期/低峰压测 |
| 基线候选 | 1,000万 | 1.5KB | 约15GB | 规划测算起点 |
| 高峰候选 | 3,000万 | 2KB | 约60GB | 峰值和恢复压测 |

上表是敏感性分析，不是现网数据结论。它不包含图片/视频、Kafka 副本、Parquet 压缩率、Iceberg metadata、ES 索引膨胀、GaussDB 索引/TOAST、快照保留和备份。必须用真实脱敏样本测量平均记录大小、事件来源比例和高峰分布。

### 4.2 Kafka 容量

至少测量：峰值 msg/s、峰值 MB/s、消息 P95/P99 大小、每主题分区数、复制因子、ISR/min ISR、保留时间、压缩、网络带宽、Consumer group 数、最大允许 lag 和最坏恢复追平时间。

Topic 设计按业务域隔离和故障语义，而不是每个设施一个 Topic。候选主题：

| Topic | 主要生产者 | 消费者 | Key 候选 |
|---|---|---|---|
| `device-raw-data` | IoTDA/设备接入适配器 | 在线 Flink、湖仓 Archive Consumer | `plateKey` 或稳定 event key，依据分区顺序需求评估 |
| `traffic-dlq` | Flink/接入适配器 | DLQ 运维和修复工具 | 原 eventId |
| `search-sync-v2-flow` | ODS CDC | ES Search Sync | `table:primaryKey` |
| `search-sync-v2-fee` | ODS CDC | ES Search Sync | `table:primaryKey` |
| `search-sync-v2-trail` | Outbox Relay | ES Search Sync | `table:cid` |
| `lakehouse-repair-events`（候选） | 历史修订/重算工具 | Silver/Gold repair consumers | `eventId`/`cid` |

禁止把不同来源的 LSN/outbox sequence 混在同一文档版本空间；跨来源事件通过自身 `eventId`/`sourceVersion` 幂等，不作数值大小比较。

### 4.3 Flink 容量

压测并记录：每个算子 records/s、busy/backpressured/idle time、checkpoint duration/size/failure、RocksDB state size、state TTL 清理、GC、网络 shuffle、Kafka lag、Sink batch/flush、数据库拒绝率、DLQ rate、每车牌轨迹点数分布和最大状态。

在线轨迹 Job、湖仓 Archive/标准化 Job、ES Search Sync、Spark 回补必须有独立资源配额和优先级。历史 backfill 不得在无配额情况下与实时轨迹 Job 争抢所有 TaskManager。

### 4.4 GaussDB/ES/Redis/Iceberg

- GaussDB：按分区裁剪、热/冷分区、索引、WAL、复制延迟、锁、VACUUM/统计信息、列存/行存能力、批量 COPY/upsert、在线查询并发测量。
- ES：按 mapping、ngram、`_source` 大小、主副本、segment merge、磁盘水位、refresh interval、PIT 并发与回灌速率测量。
- Redis：按活跃车牌、缓存 TTL、value 大小、连接数、热 key 和复制延迟测量；缓存命中与缺失都需监控。
- Iceberg/OBS：按 Parquet 压缩、目标文件大小、commit latency、manifest count、snapshot 增长、compaction 和 Trino 扫描字节测量。

生产容量规格以同硬件/同拓扑的压测曲线定稿，不提供没有测量依据的固定 Broker 数、TM 数、ES heap 或 OBS 年成本数字。

## 5. SLO 与服务预算

以下是首期验收候选值；业务确认后锁定版本。各 API 的预算需要分解到 Gateway、Backend、API、GaussDB/ES/Redis/Gold。

| 服务能力 | 候选 SLO | 指标定义 |
|---|---|---|
| 在线查询 API 可用性 | 月度 ≥99.9% | 不含经批准的维护窗口；以 API 成功请求/总请求计算，业务 4xx 不算故障 |
| 在线列表查询 | P95 ≤500ms，P99 ≤1.5s | 指定测试集、范围和并发；扩展表/跨年查询单独 SLO |
| 精确轨迹详情 | P95 ≤500ms，P99 ≤1.5s | 包含 API 读 SoR 和轨迹点反序列化 |
| Gold 大屏指标 | P95 ≤1s，P99 ≤2s | 热缓存/预聚合 API；不含任意 Trino ad-hoc |
| 实时指标 freshness | 目标 P95 ≤60s | eventTime 到对外 `asOf`；不同来源 SLA 单独定义 |
| ES 投影延迟 | P95 ≤10s，P99 ≤30s（候选） | 数据库提交到 ES 首次可查询；按源类型分别观测 |
| 湖仓 Bronze 可见延迟 | 候选 P95 ≤5min | Kafka ingestTime 到 Iceberg committedAt；按主题分别量测 |
| 湖仓 Gold 更新频率 | 5min/小时/日分层 | 按指标 SLA，不承诺所有指标都是实时 |
| 数据完整性 | 以 source offset/主键对账 100% 可解释 | 差异必须落在重试、DLQ、迟到、删除、修订或明确的排除规则中 |
| 灾难恢复 | RPO/RTO 待定 | Kafka、DB、ES、Catalog、对象存储分别定义，不得用单一 RTO 覆盖 |

## 6. 监控、日志、追踪与告警

### 6.1 必采指标

| 层 | 指标 | 告警方向 |
|---|---|---|
| 接入 | source success/error、API分页游标、水位、重试、速率、源端缺报 | 来源持续无数据/水位停滞 |
| Kafka | broker availability、under-replicated partitions、ISR、bytes in/out、consumer lag、record errors | 副本不足、lag 超恢复预算 |
| Flink | job state、checkpoint、backpressure、state size、restart count、late event、DLQ、sink errors | checkpoint 失败/重启循环/拒绝率上升 |
| GaussDB | QPS、P95/P99、连接池、锁、WAL、复制延迟、分区缺失、磁盘/IO | 主库瓶颈/复制落后/分区缺失 |
| ES | cluster health、disk watermark、rejected、bulk errors、refresh、query latency、PIT count | red/yellow 长时间、写入拒绝 |
| Redis | memory、eviction、hit ratio、hot key、replication lag、timeout | 缓存雪崩/内存逼近阈值 |
| Iceberg/OBS | archive lag、commit latency、small files、manifest count、snapshot age、object error | 归档迟滞/提交失败/元数据膨胀 |
| API | request count/latency/error by route、data source、degrade/circuit、asOf age | freshness 超 SLA/错误突增 |
| Portal/Backend |页面 API 首屏、缓存命中、降级数、导出积压、业务空数据率 | 错误空结果、页面超时、导出积压 |

### 6.2 Trace/日志字段

跨服务传递 `X-Request-Id`/W3C Trace Context；日志需带 `requestId`、service、route、tenant/org scope 摘要、eventId（不含明文车牌）、sourceSystem、dataSource、asOf、degradeReason、schemaVersion、jobId/checkpointId。禁止记录车牌明文、密码、API token、图片签名 URL 和完整原始 payload。

### 6.3 关键告警

- Source 断流、水位停止前进；
- Kafka lag 超过该源 Kafka retention 安全窗口的 30%/60%/80% 阶梯告警；
- Flink checkpoint 持续失败、job 频繁重启、反压超过阈值；
- DLQ 持续增长或单类源拒绝率突然上升；
- GaussDB 主备延迟/连接池耗尽/分区缺失；
- ES rejected/bulk fail、磁盘水位、查询 P99；
- Iceberg commit 失败、archive lag、Catalog 不可用、小文件激增；
- API `asOf` 超过 freshness SLA、fallback 持续打开、缓存命中率异常；
- 公开仓库扫描到 secrets、生产凭据过期/轮换失败、越权导出尝试。

## 7. 安全、隐私与合规

### 7.1 分级和最小化

至少划分公开/内部/敏感/高度敏感数据级别。车牌明文、车辆定位、轨迹、图片、视频、设备私有参数、用户证件/手机号等应按更高等级管理。字段分级需由数据 owner 和合规部门批准。

### 7.2 凭据与公开仓库

已审阅的 `digital-brain-portal/dev` 配置文件包含明文数据库、Redis、外部 API、视频平台、SSO/签名等凭据。必须全部视为已泄露，不在本 Spec 或 PR 中复制值。

整改要求：

1. 先轮换并撤销受影响凭据（DB、Redis、SSO、视频、外部 API、地图/天气、签名密钥等），确认依赖方已同步新值。
2. 将运行配置改为环境变量/企业 Secret Manager/Vault；仓库中只保留无敏感默认值的示例模板。
3. 对 Git 全分支和 tag 历史做 secret scan；按平台要求重写历史并通知所有 clone 重新同步；仅删除当前文件不足以消除泄露。
4. GitHub Actions/镜像/制品/日志/本地配置也扫描；为关键密钥设置轮换周期和责任人。
5. 增加 Gitleaks/TruffleHog 等扫描门禁，阻断新增明文凭据。

### 7.3 车牌与个人信息

- 明文车牌加密存储、严格限权；分析链路默认使用 HMAC plateKey。
- HMAC 密钥由 KMS/Vault 托管，支持版本轮换；普通服务日志、Prometheus labels 和 ES 聚合字段不含明文车牌。
- 导出分展示字段与全字段两条路径；全字段按最小权限、用途说明、必要审批、最大行数/时间范围、文件加密和过期销毁管理。
- 对外共享、跨管理中心查询、跨省交换必须有业务授权、审计和数据共享协议。

### 7.4 身份、组织和 API 权限

- 用户通过现有 SSO/OIDC/统一身份体系认证；服务间使用 mTLS 或 OAuth2 Client Credentials/短期 service token。
- API 从身份 token 获取 userId、roles、org scope；任何 query org/section/road 仅作为筛选，不作为授权凭证。
- Redis 缓存按组织范围、角色版本和查询参数隔离；权限变更可主动失效。
- 运维管理 API 与数据查询 API 分开；内部接口必须有 internal token + 来源网络限制 + 审计；禁止内部 token 配置为空时仍允许远程调用。

### 7.5 数据保留和删除

业务保留年限不得由技术团队自行拍定。每个数据主题登记：法律/业务保留依据、在线保留、Iceberg 保留、备份保留、ES TTL、Kafka retention、删除申请、冻结/诉讼保全、到期销毁方式。删除请求需覆盖主存储、索引、湖仓快照和备份的政策边界；如受法定保留约束，记录拒绝/延期原因。

## 8. 测试策略与生产门禁

### 8.1 测试层级

| 测试 | 覆盖范围 | 必须证据 |
|---|---|---|
| 单元/属性测试 | 事件解析、主键、方向、坐标、车牌、金额、时间、轨迹切分 | 代码覆盖与 golden fixtures |
| Schema/契约测试 | Kafka Schema、API OpenAPI、Redis JSON DTO | Schema compatibility check、跨语言 JSON golden files |
| 集成测试 | Kafka→Flink→GaussDB/Redis/DLQ；CDC/Outbox→ES；Kafka→Iceberg | 完整 offset、checkpoint、commit、DLQ 和查询报告 |
| 数据质量测试 | Bronze/Silver/Gold 唯一键、空值、时间、维度、重复、迟到、金额核对 | DQ 报告和可重放样本 |
| 新旧一致性测试 | Portal/Backend 旧 API/Redis 与新 API/Gold | 同窗口差异报告、指标负责人签字 |
| 性能测试 | 峰值流量、深分页、轨迹点、ES、Trino、导出、回填 | 机器规格、软件版本、数据集、命令、原始结果 |
| 恢复演练 | Broker、Flink、DB、ES、OBS、Catalog、Redis 故障 | RPO/RTO 实测和数据一致性报告 |
| 安全测试 | 越权、越组织、PII 泄露、导出、密钥、内部 API | 渗透/权限审计和整改记录 |

### 8.2 强制故障注入

- Kafka broker 短暂不可用、分区 leader 变更、consumer 重启、offset 重放。
- Flink TaskManager/JobManager kill、checkpoint restore、savepoint upgrade、状态 serializer 变更。
- GaussDB 主备切换、连接拒绝、慢 SQL、分区缺失、CDC slot/WAL 积压。
- ES red、bulk partial failure、PIT 过期、版本冲突、mapping 错误。
- Redis 不可用/eviction/hot key；必须验证事实链路继续工作，缓存恢复后重建。
- OBS 暂停、Catalog 不可用、Iceberg commit conflict、compaction 被中断。
- Portal API 超时/HTTP 503/业务 code 非200；UI 必须显示 stale/degraded，不得将错误转换为“无车辆”。

### 8.3 测试数据要求

必须包含真实脱敏分布：多省牌照、不同车牌颜色、不同车型、同车多门架、同事件重复、跨来源重复、入口/出口缺失、跨天/跨月/跨年、迟到、乱序、设备IP迁移、设施编码变更、GPS坐标系混杂、服务区进出场不完整、收费冲正/补记和极端金额/重量。

## 9. 灾备、备份与恢复

| 资产 | 备份/恢复要求 | 恢复核验 |
|---|---|---|
| Kafka | 主题配置、ACL、Schema、关键 offset/checkpoint 信息；若 Kafka 是短期缓冲，必须有 Iceberg/DB 可回放路径 | 从受控回放起点重建并对账 |
| GaussDB | 厂商备份/PITR/WAL/异地副本；备份加密和恢复演练 | 表行数、主键范围、轨迹详情和 Outbox 水位 |
| ES | 可由 GaussDB/Outbox 重建；重要 index template/mapping/alias 版本化 | 全量 backfill + count/content reconciliation |
| Redis | 非事实数据可重建；持久化仅作为加速恢复，不作为唯一备份 | 重启后从 SoR/Gold 预热，验证 TTL/CAS |
| OBS/Iceberg | 对象存储冗余、版本保护、桶策略和跨域复制；Catalog metadata 数据库备份 | Catalog restore、Iceberg snapshot scan、文件可读性与行数核对 |
| Flink | checkpoint/savepoint 存持久可靠存储；作业参数和 jar digest 版本化 | restore 后状态/offset/输出无丢失和重复计数 |
| Portal/Backend | 容器镜像、环境配置 Secret 引用、数据库备份 | 恢复后 API baseURL、权限、页面和缓存兼容 |

RPO/RTO 由业务按在线事实、实时轨迹、湖仓归档和分析 Gold 分别确认。不能将 Redis 恢复时间当作车辆历史恢复时间，也不能把 ES 索引恢复时间当作历史归档恢复时间。

## 10. 发布、灰度与回滚

### 10.1 发布顺序

1. 主数据/事件 Schema 和 Registry 先发布，保持向后兼容。
2. Kafka Topic、ACL、Schema Registry、DLQ 和监控先部署。
3. 湖仓 Catalog、OBS bucket、Iceberg Bronze/Silver/Gold DDL 和维护任务部署。
4. 独立 Archive Consumer 以 shadow 模式运行，校验 offset 连续性和 Bronze 完整性。
5. Silver 标准化、Gold 指标以 shadow 方式计算；与现有 API/Portal 结果核对。
6. `car-monit-api` 发布新 Portal Metrics API（初始 feature flag 关闭）。
7. Backend/Portal 发布 Adapter/Client，但默认仍旧读；新旧双读只对比不展示。
8. 灰度开关按组织/用户/页面逐级开启；观察数据正确、freshness、成功率、P95/P99、降级和导出审计。
9. 业务负责人和数据 owner 签收指标口径后扩大；保留旧系统回滚窗口。
10. 停用旧外部汇总服务前，确认没有其他消费者、报表、定时任务和历史回溯依赖。

### 10.2 回滚条件

出现以下任一情况立即停止扩大灰度，视影响关闭对应新读开关：

- 新旧指标差异超阈值或无法解释；
- API freshness 超过 SLA，或 Gold 数据延迟造成页面时序错乱；
- 越权/敏感数据暴露；
- ES/Gold 故障导致查询不可用，且 fallback 不能提供正确明确的降级结果；
- Kafka Archive lag 逼近 retention 安全窗口；
- Iceberg commit 失败或 schema 漂移导致数据丢失/重复；
- Portal 页面出现空数据误报、金额/车辆数明显偏差或导出越权。

回滚只关闭受影响业务域的 `portal.metrics.{domain}.enabled` 或 Backend `api-first` 开关，不应回滚全平台 Kafka/Flink/Iceberg；旧读链路保留直到验收窗口关闭。

## 11. 生产验收清单

### 11.1 架构/数据

- [ ] 3仓基线、生产版本、API URL、数据源、实际调度任务已核实。
- [ ] 8类流水事件源、主键、时间列、更新/删除语义、owner 和接入方式登记完整。
- [ ] Bronze 可按 source topic/partition/offset 回查原始事件。
- [ ] Silver 统一事件、方向、车牌、时间、坐标、设施维度和质量字段通过契约测试。
- [ ] Gold 指标字典通过业务签字，精确/近似 distinct 明确。
- [ ] `trailtype` 历史语义冲突已由 ADR 处置，旧 API 映射通过回归测试。
- [ ] 数据修复、重放、删除、快照和历史重算均有演练。

### 11.2 平台/可靠性

- [ ] Kafka 副本、保留、lag 恢复和 DLQ 通过测试。
- [ ] Flink checkpoint/savepoint、反压和 Job 重启通过测试。
- [ ] GaussDB CDC 能力探测完成，fallback 路径通过演练。
- [ ] ES 版本/重放/删除/对账通过测试。
- [ ] Iceberg Catalog、OBS 权限、compaction、snapshot expiry、备份恢复通过测试。
- [ ] Trino 查询并发和对象存储扫描成本达到约定门槛。
- [ ] 生产容量规格有真实数据/硬件/版本/命令/结果证据。

### 11.3 应用/安全

- [ ] Portal 和 Backend 无任何直接数据库/ES/Kafka/Iceberg 访问新路径。
- [ ] API 对组织范围下推，越权/越机构测试通过。
- [ ] PII/HMAC/KMS/日志脱敏/导出审计通过安全评审。
- [ ] 所有公开仓库凭据轮换，Git 历史清理和 Secret Scan 门禁完成。
- [ ] 响应有 `asOf/source/freshness/degraded/quality`。
- [ ] API 超时、熔断、限流、降级、导出任务和错误码通过契约测试。
- [ ] 灰度、停止放量、按域回滚和灾备恢复演练完成。

### 11.4 业务签收

- [ ] 收费额、门架流量、收费站进出量、省界过境、服务区车流、交通事件和设备在线率的计算口径签字。
- [ ] 新旧页面同筛选条件、同数据截止时间的对比报告通过。
- [ ] 业务 owner 接受迟到修订、近似指标、数据降级和历史重算展示方式。
- [ ] 原有外部汇总服务和 Redis Key 停用有消费者盘点与变更审批。

## 12. 运维操作手册最低要求

每个运行组件上线时必须补齐专属 Runbook：服务健康检查、容量扩展、滚动升级、密钥轮换、死信检查/重放、offset 与 checkpoint 操作、历史回灌、数据对账、灾备恢复、回滚、日志查询和告警联系人。危险动作（重置 offset、删除索引、Iceberg snapshot expiry、对象存储清理、生产 SQL 修复）必须有 dry-run、二人审批和执行证据。

## 13. 责任矩阵（建议）

| 工作 | 业务数据 owner | Portal/Backend | API/在线数据 | 湖仓平台 | 运维/安全 |
|---|---|---|---|---|---|
| 事件来源定义/业务口径 | A/R | C | C | C | I |
| API DTO 和权限 | C | R（消费端） | A/R | C | C |
| Kafka/在线 Flink/SoR | C | I | A/R | C | R（平台） |
| Iceberg Bronze/Silver/Gold | A（语义） | I | C | R | R（平台） |
| Portal 页面与兼容迁移 | C | A/R | R（接口） | C | I |
| 密钥、网络、审计、备份 | C | C | R | R | A/R |
| 上线放量/回滚 | A（业务签收） | R | R | R | A（变更门禁） |

说明：A=最终负责，R=执行负责，C=协商，I=知会。实际组织/人员由项目负责人补齐。

## 14. 当前未决、必须现场验证

1. 生产中 `digital-brain-portal` 实际运行的分支、commit、JDK/Spring 版本、数据库/Redis 和外部服务端点。
2. IoTDA/设备接入是否已把所有 8 类车辆来源事件发布到 `device-raw-data`，以及消息量、分区、保留和实际 payload 大小。
3. 目标 GaussDB 内核/版本/部署方式是否支持 `pgoutput`/logical decoding、复制槽、WAL/CDC 相关参数。
4. OBS/S3 对象存储产品、Catalog、Trino/Spark/Flink 兼容矩阵和企业统一认证方式。
5. 车牌隐私等级、明文查询范围、数据留存期限、跨管理中心/跨省共享审批要求。
6. Portal 每个 Redis Key 当前真实生产者和刷新周期；本文通过消费者侧代码只能识别读取模型，不能据此推断生产者。
7. 省界称重、服务区进出、GPS 历史定位和交通事件的可用历史接口及回补能力。
8. Gold 指标的distinct、跨日、退款/冲正、缺失采样和迟到事件规则。

在上述事项完成前，不得批准全量切换或宣布湖仓链路生产就绪。