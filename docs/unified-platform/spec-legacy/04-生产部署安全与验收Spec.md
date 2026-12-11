# 04. 生产部署、安全、SLO 与验收 Spec（v1.0）

> **谱系声明（v1.3）**：本文属 2026-12-10 的 `spec` 谱系（v1.0-spec），仅作为接口矩阵、契约与工具链的来源保留。架构、保留期、容量与成本口径**一律以 [v1.3 基线](../README.md) 与 [v1.0/](../v1.0/00-README.md) 为准**；本文架构结论不再维护。


- 版本：v1.0（替代 v0.1）
- 日期：2026-12-11
- 状态：**验收基线**；容量、SLO、保留期、版本以本文件为默认值，现场复核只允许“收紧”不允许“静默放宽”
- 关联：[07 容量](./07-容量模型与成本基线.md)、[06 图片](./06-湖仓存储与图片对象方案.md)、[10 实施路线](./10-实施路线与迁移Runbook.md)、[05 ADR](./05-ADR与待决事项.md)（ADR-009/010/011/019/020/021）

---

## 1. 上线约束

1. 本文“目标值”是验收设计目标，不是现网已达成的承诺。
2. 现有 `car-monit-flink` 生产兼容基线以当前代码/README 为准；`docs/flink/23` 的升级实验结果与生产版本分开记录。
3. 目标数据库版本必须逐项执行 SQL/CDC/分区/索引/列存能力探测；兼容 PostgreSQL 的测试通过**不能**代替目标版本通过。
4. Iceberg/OBS/StarRocks/Trino/Spark 必须独立环境验收，不得直连生产库做未审批 DDL 或全量扫描。
5. Portal、Backend、API、Flink、湖仓的部署与发布必须有独立变更单、灰度开关、回滚步骤和证据留存。
6. **任何未签字的 OPEN 项**保持阻断状态；不得用“先上线再补”绕过。

---

## 2. 环境与部署拓扑

| 环境 | 用途 | 要求 |
|---|---|---|
| DEV | 开发自测 | 可单机；数据脱敏 |
| TEST/PERF | 功能 + 压测 | 结构与生产同构；资源可 1/4 |
| PREPROD | 真实身份/网络/密钥/备份演练 | 与生产同拓扑，数据脱敏或合成 |
| PROD | 生产 | 只经审批发布 |

### 2.1 部署单元

| 单元 | 组件 | HA/扩展 | Owner |
|---|---|---|---|
| 门户域 | `digital-brain-portal` | 无状态水平扩展 | Portal |
| 管理域 | `car-monit-backend` | 无状态水平扩展 | Backend |
| 数据服务域 | `car-monit-api`（查询/轨迹/导出/指标） | 多副本；**无定时任务** | API |
| 调度域 | `car-monit-scheduler` | 2 副本 + DB lock | API |
| 物化域 | `metrics-materializer` | 2 副本 + DB lock | 湖仓/API |
| Backend ETL 域 | `dws-worker` | 1～2 副本 + DB lock | Backend |
| 导出域 | `export-worker` | 2～4 副本 | API |
| 消息域 | Kafka（分层存储） | 6 Broker / 3 AZ | 平台 |
| 实时计算域 | Flink 在线 / Archive / Silver / Gold | 独立资源池 | 平台 |
| 在线数据域 | GaussDB / ES / Redis | 主备 / 多节点 | DBA |
| 湖仓存储域 | OBS / Iceberg Catalog | 多 AZ / 元数据主备 | 平台 |
| 分析域 | StarRocks / Trino / Spark | FE 3 / BE 6；Trino 弹性 | 平台 |
| 媒体域 | 图片网关 / OBS 图片桶 | 多副本 | 平台 |
| 可观测域 | Prometheus/Grafana/日志/APM | 独立 | 运维 |

> `dws-worker` 是 v1.0 新增部署单元：把 `DwsEtlService` 从 API 迁出，解决“API 读 MySQL 业务库”的网络与职责矛盾（P1-02）。

---

## 3. 网络策略

### 3.1 域间访问矩阵

| 源 → 目标 | 允许 | 端口/协议 | 说明 |
|---|---|---|---|
| Portal/Backend → API Gateway | ✅ | 443/mTLS | 只走 API |
| API → GaussDB | ✅ | 5432/TLS | 只读/读写按端点 |
| API → ES | ✅ | 9200/TLS | 查询/运维分离 |
| API → Redis | ✅ | 6379/TLS | 缓存 |
| API → StarRocks | ✅ | 9030/MySQL 协议 | 只读 |
| API → OBS（图片） | ✅ | 443 | 签名/代理 |
| API → Backend introspection | ✅ | 443/mTLS | 导出审批 |
| Flink 在线 → Kafka/GaussDB/Redis | ✅ | — | 不访问 OBS 湖仓桶 |
| Flink Archive → Kafka/OBS/Catalog | ✅ | — | 不访问 GaussDB |
| Silver/Gold → OBS/Catalog/StarRocks | ✅ | — | 不访问在线库 |
| **dws-worker → MySQL `carmonitdb`** | ✅ | 3306/TLS | **仅此单元**，只读账号 |
| dws-worker → GaussDB `dws_*` | ✅ | 5432/TLS | 写 `dws_*` |
| API → MySQL `carmonitdb` | ❌ | — | 迁移后禁止 |
| Portal/Backend → GaussDB/ES/Kafka/Iceberg/Trino/StarRocks/OBS | ❌ | — | 一律拒绝 |
| 互联网 → 任何管理端口 | ❌ | — | Kafka/ES/Flink UI/Trino/Catalog/StarRocks FE |

### 3.2 说明

- 现状 `DwsEtlService` 在 API 进程内读 MySQL，与“API 只访问 GaussDB/ES/Redis”矛盾。v1.0 的处理是**把 ETL 移到独立 `dws-worker`**，给它单独的网络策略、只读账号与限流；API 只保留 `dws_*` 只读视图。
- 在 `dws-worker` 上线前，`etl.enabled=false` 必须保持 false；不得以“代码存在”当作生产可用。
- 所有服务间调用 mTLS 或服务身份令牌；高危管理 API 加 allowlist + 审计 + 防重放。

---

## 4. 版本与 BOM

每次发布建立 BOM/SBOM，锁定：

| 类别 | 必锁项 |
|---|---|
| 运行时 | JDK、Spring Boot、OS 镜像、容器 digest |
| 消息 | Kafka broker/client、Schema Registry、分层存储插件 |
| 计算 | Flink、Iceberg runtime、Parquet、Spark |
| 存储 | GaussDB 内核/驱动、ES server/client、Redis server/client、StarRocks FE/BE |
| 湖仓 | Iceberg Catalog、Trino、OBS SDK、KMS SDK |
| 安全 | JWT/JWKS 库、mTLS 证书链、Secret Manager SDK |
| 质量 | 依赖许可证、漏洞扫描、SBOM 归档 |

**版本矩阵（待 POC 锁定，不在本文写死）**：

| 组合 | 必须验证 |
|---|---|
| Flink × Iceberg | 写入语义、checkpoint、schema/partition evolution |
| Spark × Iceberg | rewrite/expire/orphan、MERGE |
| Trino × Iceberg | 分区裁剪、delete file 读取、权限 |
| StarRocks × Iceberg | external catalog、类型映射、MV 刷新 |
| Kafka × 分层存储 | 远端读、retention、offset 一致性 |
| GaussDB × CDC | 逻辑解码/复制槽/WAL 保留（不支持则降级 Outbox） |

生产基线不得从实验文档直接抄版本号；每项升级核实 connector 兼容、state serializer、savepoint restore、Java 编译目标与 API breakage。

---

## 5. SLO（含 QPS/并发/数据集）

> 没有 QPS 和数据集定义的 P95 不是 SLO。下表是**验收口径**。

| 能力 | QPS/并发 | 数据集 | P95 | P99 | 可用性 |
|---|---|---:|---:|---:|---:|
| 主键详情 | 200 QPS | 热窗口 7d/90d | ≤300ms | ≤800ms | 99.9% |
| 轨迹详情（热） | 100 QPS | 单行程 ≤2,000 点 | ≤500ms | ≤1.2s | 99.9% |
| 轨迹详情（冷） | 10 QPS | Iceberg 90d～3y | ≤3s | ≤8s | 99.5% |
| 列表/组合查询 | 150 QPS | 90d，单页 ≤200 行 | ≤800ms | ≤2s | 99.9% |
| 模糊检索 | 50 QPS | 90d，单页 ≤100 行 | ≤500ms | ≤1.5s | 99.5% |
| 指标查询（缓存） | 300 QPS | Gold 预聚合 | ≤200ms | ≤500ms | 99.95% |
| 指标查询（未缓存） | 50 QPS | 90d 聚合 | ≤1s | ≤2.5s | 99.9% |
| 事件检索 | 50 QPS | 90d | ≤800ms | ≤2s | 99.5% |
| 导出提交 | 20 QPS | — | ≤2s | ≤5s | 99.9% |
| 导出完成（展示字段） | 3 并发/用户 | ≤500 万行 | ≤5min | ≤10min | — |
| 导出完成（全字段） | 1 并发/用户 | ≤1 亿行 | ≤30min | ≤60min | — |
| 图片签名 URL | 200 QPS | — | ≤50ms | ≤150ms | 99.95% |
| 图片下载（热） | 500 QPS | Standard | ≤300ms | ≤800ms | 99.9% |
| 实时指标 freshness | — | eventTime→asOf | ≤60s | ≤120s | — |
| Gold 5min 指标 | — | — | ≤6min | ≤10min | — |
| Gold 日指标 | — | — | ≤26h（T+1 06:00 前） | — | — |
| ES 投影延迟 | — | DB 提交→可查 | ≤10s | ≤30s | — |
| Bronze 可见延迟 | — | ingest→commit | ≤1min | ≤3min | — |

**预算分解**（示例：列表 P95 800ms）：Gateway 30ms + API 40ms + StarRocks 600ms + 序列化 50ms + 网络 80ms。任一段超预算需单独优化，不得靠“加机器”掩盖。

---

## 6. 监控、日志、追踪

### 6.1 必采指标

| 层 | 指标 | 告警 |
|---|---|---|
| 接入 | source success/error、游标水位、重试、源端缺报 | 断流/水位停滞 |
| Kafka | URP、ISR、bytes in/out、lag、分层存储远端读失败 | 副本不足/lag 超恢复预算 |
| Flink | job state、checkpoint、反压、state size、restart、late、DLQ、sink error | checkpoint 失败/重启循环 |
| GaussDB | QPS、P95/P99、连接池、锁、WAL、复制延迟、分区缺失、磁盘 | 主库瓶颈/复制落后 |
| ES | health、disk watermark、rejected、bulk error、refresh、PIT | red/yellow、写入拒绝 |
| Redis | memory、eviction、hit ratio、hot key、复制延迟 | 雪崩/内存逼近 |
| Iceberg/OBS | archive lag、commit latency、小文件、manifest、snapshot age、object error | 归档迟滞/提交失败 |
| StarRocks | BE 磁盘、查询排队、MV 刷新延迟、导入失败 | 磁盘/排队/刷新滞后 |
| Trino | 查询排队、扫描字节、失败率 | 大查询拖垮集群 |
| API | 按路由的 QPS/延迟/错误、data source、degrade、asOf age | freshness 超 SLA |
| 门户/后台 | 首屏、缓存命中、降级数、导出积压、空数据率 | 错误空结果/页面超时 |
| 图片 | 上传成功率、P95、带宽、对象缺失、解冻队列 | 失败率 >1%/带宽 >80% |

### 6.2 日志与 Trace 字段

`requestId`、`traceId`、service、route、tenant/org 摘要、`eventId`（不含明文车牌）、`sourceSystem`、`dataSource`、`asOf`、`degradeReason`、`schemaVersion`、`jobId/checkpointId`。

**禁止**记录：车牌明文、密码、token、图片签名 URL、完整原始 payload、身份证/手机号。

### 6.3 关键告警（按严重度）

| P | 告警 | 响应 |
|---|---|---|
| P0 | 在线写入中断 >5min；越权访问；密钥泄露 | 立即 |
| P0 | Kafka lag > retention 安全窗口 80% | 立即 |
| P1 | Bronze 归档 lag >30min；`pre_bronze_gap` 新增 | 15min |
| P1 | ES red；StarRocks BE 不可用；GaussDB 主备切换 | 15min |
| P1 | 导出任务失败率 >5%；图片上传失败率 >1% | 30min |
| P2 | Gold freshness 超 SLA 2 倍；缓存命中率骤降 | 1h |
| P2 | 小文件激增；manifest 膨胀；快照过期失败 | 4h |
| P2 | 成本日环比 >30% | 次日 |

---

## 7. 安全、隐私与合规

### 7.1 数据分级

| 级别 | 示例 | 要求 |
|---|---|---|
| 公开 | 路网静态信息 | 常规 |
| 内部 | 聚合指标、设备清单 | 登录 + 机构 |
| 敏感 | 车辆轨迹、通行记录 | 机构范围 + 审计 |
| 高敏 | 车牌明文、图片、证件/手机号、省界重点车辆 | 最小权限 + 二次审批 + 水印 + 全审计 |

### 7.2 凭据与公开仓库

已审阅的 `digital-brain-portal/dev` 配置包含明文数据库、Redis、外部 API、视频、SSO/签名凭据。**全部视为已泄露**。

整改：

1. 轮换并撤销受影响凭据（DB/Redis/SSO/视频/外部 API/地图/天气/签名），确认依赖方同步。
2. 运行配置改环境变量/Secret Manager；仓库只留无敏感默认值的模板。
3. 全分支/tag 历史 secret scan；按平台要求重写历史并通知 clone 重同步。
4. CI/镜像/制品/日志/本地配置同样扫描；关键密钥设轮换周期与责任人。
5. Gitleaks/TruffleHog 门禁，阻断新增明文凭据。

### 7.3 车牌与个人信息

- 在线 `plateGroupKey`；湖仓 `plateToken=HMAC-SHA-256(KMS keyVersion, plateGroupKey)`。
- 明文只存加密字段/受限表；日志、Prometheus label、ES 聚合字段不含明文。
- 导出分展示/全字段；全字段需审批、用途、行数上限、加密、过期销毁。
- 跨管理中心/跨省共享需业务授权 + 审计 + 数据共享协议。
- 密钥轮换带 keyVersion，支持双版本检索或受控重算；禁止 Portal/Backend 独立计算 token。

### 7.4 身份与 API 权限

- 用户经 UUM/SSO 认证；BFF 签短期 JWT；API 验签并求交 org scope。
- 服务间 mTLS / OAuth2 Client Credentials。
- 运维管理 API 与数据 API 分离；内部 token 必须配网络限制 + 审计；**配置为空时拒绝远程调用**。
- 缓存键含 tenant/scope/permVersion，禁止跨权限复用。

### 7.5 Trino / StarRocks 权限

- Trino：按 catalog/schema/table 授权；行级过滤用视图 + `current_user`/`orgScope` 会话属性；禁止分析用户拿 OBS 长期凭据。
- StarRocks：库/表级 RBAC；Gold 表只读账号；ETL 账号与查询账号分离。
- 分析查询必须带资源组与超时；大查询进队列，不与大屏共享资源组。

### 7.6 数据保留与删除

见 [附录 G 保留与 PII 矩阵](../appendix/G-数据保留与PII矩阵.csv)。原则：

- 保留期由业务/法务/档案/成本共同确认，技术团队不自行拍定。
- 每个主题登记：依据、在线保留、Iceberg 保留、备份保留、ES TTL、Kafka retention、删除申请、冻结/保全、到期销毁方式。
- 删除覆盖主存储、索引、湖仓快照、备份；受法定保留约束时记录拒绝/延期原因。
- 图片保留类见 06 §6。

---

## 8. 测试策略与生产门禁

### 8.1 测试层级

| 测试 | 覆盖 | 证据 |
|---|---|---|
| 单元/属性 | 解析、主键、方向、坐标、车牌、金额、时间、轨迹切分 | 覆盖率 + golden |
| Schema/契约 | Kafka Schema、OpenAPI、Redis DTO | 兼容检查、跨语言 golden |
| 集成 | Kafka→Flink→GaussDB/Redis/DLQ；CDC→ES；Kafka→Iceberg | offset/checkpoint/commit/DLQ 报告 |
| 数据质量 | 唯一键、空值、时间、维度、重复、迟到、金额 | DQ 报告 + 可重放样本 |
| 新旧一致性 | 旧 API/Redis vs 新 API/Gold | 同窗口差异报告 + 签字 |
| 性能 | 峰值、深分页、轨迹、ES、Trino、导出、回填 | 规格/版本/数据集/命令/原始结果 |
| 恢复 | Broker/Flink/DB/ES/OBS/Catalog/Redis 故障 | RPO/RTO 实测 |
| 安全 | 越权、越组织、PII、导出、密钥、内部 API | 渗透/权限审计 |

### 8.2 强制故障注入

- Kafka broker 不可用、leader 变更、consumer 重启、offset 重放、分层存储远端不可读。
- Flink TM/JM kill、checkpoint restore、savepoint 升级、serializer 变更。
- GaussDB 主备切换、连接拒绝、慢 SQL、分区缺失、CDC slot/WAL 积压。
- ES red、bulk partial failure、PIT 过期、版本冲突、mapping 错误。
- Redis 不可用/eviction/hot key（事实链路必须继续）。
- OBS 暂停、Catalog 不可用、Iceberg commit 冲突、compaction 中断。
- StarRocks BE 宕机、MV 刷新失败、导入积压。
- Portal API 超时/503/业务 code 非 200 → UI 显示 stale/degraded，不得显示“无车辆”。

### 8.3 测试数据

必须包含：多省牌照、不同颜色、不同车型、同车多门架、重复事件、跨来源重复、出入口缺失、跨天/月/年、迟到、乱序、设备 IP 迁移、设施编码变更、GPS 坐标系混杂、服务区进出不完整、收费冲正/补记、极端金额/重量、图片缺失/损坏/重复。

---

## 9. 灾备

| 资产 | 备份/恢复 | 核验 |
|---|---|---|
| Kafka | 主题配置/ACL/Schema/关键 offset；短期缓冲，可由 Iceberg/DB 回放 | 从受控起点重建并对账 |
| GaussDB | 厂商备份/PITR/WAL/异地副本；加密与演练 | 行数、主键范围、轨迹、Outbox 水位 |
| ES | 可由 GaussDB/Outbox 重建；template/mapping/alias 版本化 | 全量 backfill + count/content 对账 |
| Redis | 非事实，可重建；持久化仅加速 | 重启后从 SoR/Gold 预热 |
| OBS/Iceberg | 多 AZ、版本保护、跨区复制（子集）；Catalog 元数据备份 | Catalog restore、snapshot scan、行数核对 |
| StarRocks | 本地表可由 Gold 重建；MV 定义版本化 | 重建后 checksum 一致 |
| Flink | checkpoint/savepoint 持久化；jar digest 版本化 | restore 后无丢失/重复 |
| 图片 | 多 AZ；法务子集跨区 | 抽样可读、sha256 一致 |

### RPO/RTO（建议，需业务签字）

| 资产 | RPO | RTO |
|---|---|---|
| 在线事实（GaussDB） | ≤1min | ≤30min |
| 实时轨迹（Redis） | ≤5min（可重建） | ≤15min |
| 原始归档（Bronze） | ≤5min（Kafka 未丢） | ≤2h |
| Gold 指标 | ≤1h | ≤4h |
| 图片（Standard/IA） | ≈0（多 AZ） | ≤30min |
| 图片（Archive/Cold） | ≤24h | ≤8h（含解冻） |
| 分析查询（StarRocks/Trino） | 可重建 | ≤4h |

不得用 Redis 恢复时间当车辆历史恢复时间，也不得用 ES 恢复时间当归档恢复时间。

---

## 10. 发布、灰度与回滚

### 10.1 发布顺序

1. Schema/Registry/维度先发布，保持向后兼容。
2. Kafka Topic/ACL/Schema/DLQ/监控。
3. Catalog/桶/Iceberg DDL/维护任务。
4. Archive shadow，校验 offset 连续与 Bronze 完整。
5. Silver/Gold shadow，与现有结果核对。
6. API 发布 Portal Metrics（flag off）。
7. Portal/Backend Adapter 发布，默认旧读。
8. 按组织/用户/页面灰度。
9. 业务与数据 Owner 签收口径后扩量。
10. 停旧外部统计前确认无其他消费者。

### 10.2 回滚

- 只关闭受影响域的 `portal.metrics.<domain>.enabled` 或 Backend `api-first`，不回滚全平台。
- ES 回滚：`activate?engine=legacy` + 别名指回旧索引，旧索引保留 ≥7 天。
- ES 切换与回滚用 `tools/unified-platform/es_cutover.py`：`readiness` 生成就绪报告（文档数/REBUILD 域清零/payloadHash 抽样/签字人），`activate` 校验报告后做单次原子别名切换，`rollback` 从状态文件恢复；报告不合格或别名指向不符时拒绝执行且不改动别名。
- 湖仓回滚：Silver/Gold 按 Iceberg snapshot 回退；不影响在线。
- 图片回滚：切回旧桶/旧签名服务；对象不删除。

---

## 11. 生产验收清单

### 11.1 架构/数据

- [ ] 三仓基线、生产版本、API URL、数据源、调度任务已核实。
- [ ] 452 端点 100% 处置码；`MIGRATE/ADAPT` 有目标与契约测试。
- [ ] 8 类流水 + 扩展来源的主键、时间列、更新/删除语义、owner 登记完整。
- [ ] Bronze 可按 topic/partition/offset 回查原始事件。
- [ ] Silver 方向/车牌/时间/坐标/维度/质量通过契约测试。
- [ ] Gold 指标注册表签字，精确/近似明确。
- [ ] `trailtype` 映射与现网一致，`completionStatus/routeScope` 通过 golden。
- [ ] 修订流可重放，tombstone 生效，在线行为未变。
- [ ] 数据修复/重放/删除/快照/重算演练完成。

### 11.2 平台/可靠性

- [ ] Kafka 副本/保留/分层存储/lag 恢复/DLQ 通过。
- [ ] Flink checkpoint/savepoint/反压/重启通过。
- [ ] GaussDB CDC 能力探测完成，fallback 演练。
- [ ] ES 五步门禁 + `REBUILD` 域 + `payloadHash` 对账通过。
- [ ] Iceberg Catalog/权限/compaction/snapshot expiry/备份恢复通过。
- [ ] StarRocks MV 刷新与 Gold 一致，BE 故障可降级。
- [ ] Trino 并发与扫描成本达标，资源组隔离生效。
- [ ] 图片上传/下载/生命周期/解冻/删除审计通过。
- [ ] 容量规格有真实数据/硬件/版本/命令/结果证据。

### 11.3 应用/安全

- [ ] Portal/Backend 无任何直连存储的新路径。
- [ ] API org scope 下推，8 类越权测试通过。
- [ ] 导出审批 + introspection + 审计通过；共享 token 不能导出。
- [ ] PII/HMAC/KMS/日志脱敏/图片水印通过安全评审。
- [ ] 公开仓库凭据轮换、历史清理、Secret Scan 门禁完成。
- [ ] 响应有 `asOf/source/freshness/degraded/quality`。
- [ ] 超时/熔断/限流/降级/导出/错误码契约测试通过。
- [ ] 灰度、停量、按域回滚、灾备演练完成。

### 11.4 业务签收

- [ ] 收费额、门架流量、站进出、省界、服务区、事件、设备在线率口径签字。
- [ ] 同筛选、同截止时间的新旧对比报告通过。
- [ ] 业务接受迟到修订、近似指标、降级、历史重算展示方式。
- [ ] 旧外部统计与 Redis Key 停用有消费者盘点与变更审批。
- [ ] `pre_bronze_gap` 可接受性签字。
- [ ] `M5-B`（逃费/稽核/收入/预警）边界签字。

---

## 12. Runbook 最低要求

每个组件上线必须补齐：健康检查、容量扩展、滚动升级、密钥轮换、DLQ 检查/重放、offset/checkpoint 操作、历史回灌、数据对账、灾备恢复、回滚、日志查询、告警联系人。

危险动作（重置 offset、删索引、snapshot expiry、对象清理、生产 SQL 修复、生命周期变更）必须 **dry-run + 二人审批 + 执行证据**。

---

## 13. 责任矩阵

| 工作 | 业务 Owner | Portal/Backend | API/在线 | 湖仓 | 运维/安全 |
|---|---|---|---|---|---|
| 事件来源/口径 | A/R | C | C | C | I |
| API DTO/权限 | C | R | A/R | C | C |
| Kafka/在线 Flink/热库 | C | I | A/R | C | R |
| Bronze/Silver/Gold | A（语义） | I | C | R | R |
| StarRocks/Trino 服务 | C | I | R | A/R | R |
| 图片存储/生命周期 | C | I | R | R | A/R |
| 页面迁移 | C | A/R | R | C | I |
| 密钥/网络/审计/备份 | C | C | R | R | A/R |
| 放量/回滚 | A（签收） | R | R | R | A（门禁） |

A=最终负责，R=执行，C=协商，I=知会。

---

## 14. 必须现场验证

1. Portal 生产实际分支/commit/JDK/DB/Redis/外部端点。
2. 8 类来源是否全部进 Kafka，消息量/分区/保留/payload 大小。
3. 目标数据库内核/版本/部署方式是否支持逻辑解码、复制槽、WAL 保留。
4. OBS/Catalog/Trino/Spark/StarRocks 版本、HA、备份、互操作。
5. 车牌隐私等级、明文查询范围、保留期限、跨域共享审批。
6. 每个 Redis Key 的真实生产者与刷新周期。
7. 省界称重、服务区进出、GPS 历史、交通事件的历史接口与回补能力。
8. Gold 指标 distinct/跨日/退款冲正/缺失采样/迟到规则。
9. Kafka 是否支持分层存储；不支持时的 retention 与缺口签字。
10. 图片真实张数/大小/补传比例/保留要求。

在上述完成前，不得批准全量切换或宣布湖仓生产就绪。
