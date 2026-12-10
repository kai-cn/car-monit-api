# 数字大脑 × 车辆监测 × 湖仓一体：统一架构与迁移 Spec

- 文档版本：v0.1
- 日期：2026-12-10
- 文档类型：生产级总体架构、数据契约、接口迁移与验收规格
- 主维护仓库：`kai-cn/car-monit-api`
- 文档分支：`docs/unified-digital-brain-lakehouse-spec`
- 基线分支：`iot-flink-deepseek`
- 基线提交：`7abd157ac986c57bb3706856341e5648993d9a97`
- 状态：**架构与迁移设计稿，待业务口径、平台能力和部署现场评审；不是生产变更授权**

> **当前可执行规格集**：[`v1.0/`](./v1.0/00-README.md)（v1.1 架构复核版，2026-12-10）。本文是 v0.1 方向性文档，保留作为决策历史与背景依据；两者冲突时以 `v1.0/` 为准。

> 本文将 `digital-brain-portal`、`car-monit-backend`、`car-monit-api` 和新增湖仓平台定义为一个分层业务系统。它不要求三个仓库合并，也不要求把 Kafka/Flink/Iceberg 塞入数字大脑门户。主设计维护在 `car-monit-api`，其余仓库通过可版本化 API、事件契约和迁移清单协作。

## 1. 文档索引

| 文档 | 解决的问题 | 主要读者 |
|---|---|---|
| [01-总体架构设计](./01-总体架构设计.md) | 系统边界、目标拓扑、组件职责、存储权威、部署与容量策略 | 架构师、平台负责人、运维、DBA |
| [02-统一事件模型与湖仓数据契约](./02-统一事件模型与湖仓数据契约.md) | 原始事件信封、8类车辆来源、维度、Bronze/Silver/Gold、演进和质量规则 | 数据研发、Flink、湖仓、数据治理 |
| [03-digital-brain-portal接口迁移Spec](./03-digital-brain-portal接口迁移Spec.md) | 门户业务模块与新API映射、兼容Redis读模型、双轨核对和灰度切换 | Portal、Backend、API研发 |
| [04-生产部署安全与验收Spec](./04-生产部署安全与验收Spec.md) | 部署域、容量验证、安全、SLO、测试、灾备、上线和回滚 | 平台运维、安全、测试、项目负责人 |
| [05-ADR与待决事项](./05-ADR与待决事项.md) | 架构决策记录、待业务确认口径、交付责任和决策门禁 | 项目决策人、业务专家、技术负责人 |

## 2. 一句话架构决策

**`digital-brain-portal` 负责门户业务展示与管理；`car-monit-backend` 负责管理端业务编排和权限界面；`car-monit-api` 是车辆流水、轨迹、查询、导出和在线数据服务的唯一业务数据访问入口；独立湖仓平台保存可追溯的历史原始数据、标准数据和分析主题。**

- 在线事实查询：GaussDB（或经目标版本验证的兼容数据库）是在线业务记录的系统记录源（SoR）。
- 模糊检索和大范围分页：Elasticsearch 是可重建的查询投影，不是事实源。
- 实时缓存：Redis 保存短时状态、热点指标和兼容读模型，不承担全量历史流水归档。
- 长期历史与跨主题分析：OBS/S3 + Iceberg 是新增的数据资产层；Trino 面向分析查询，Spark/Flink 承担批流计算。
- 门户与 Backend 不直连 Kafka、Flink、Iceberg、Trino、GaussDB 或 ES；通过受控 API 和缓存适配器消费业务数据。

## 3. 仓库基线与事实边界

| 系统 | 本次核对基线 | 已核实的定位 |
|---|---|---|
| `digital-brain-portal` | `dev`，`11364814b794dd32cc0c52cf96cd7726ef2ceadc`，提交日期 2026-02-06 | Java 8 / Spring Boot 2.2.1 的多模块门户应用；大屏业务大量读取 Redis 并调用 TrafficFlow、BrainFlowRank、视频、位置、称重、服务区等外部 API |
| `car-monit-backend` | `master`，`c78d3dd30b3b9f7cebe048d50ddf595916867a64`，提交日期 2026-12-04 | RuoYi 系后台和管理端；`vehicleMonitor.baseUrl` 指向 `car-monit-api`，已存在类型化 `TrafficApiClient`、超时/重试/熔断、缓存和灰度降级设计 |
| `car-monit-api` | `iot-flink-deepseek`，`7abd157ac986c57bb3706856341e5648993d9a97`，提交日期 2026-12-09 | 多源流水、轨迹、Kafka/Flink、GaussDB、Redis、ES、CDC/Outbox、查询与导出实现和测试文档 |

重要限制：`digital-brain-portal/dev` 快照比其他两个基线早约十个月；代码中存在公开仓库明文凭据，且部分定时任务配置关闭或 Bean 注解被注释。本文只能把它作为遗留代码基线，不能推断当前生产环境仍按该配置运行。上线前必须重新盘点生产部署、数据源、实际 API 版本、凭据和任务运行状态。

本次文档落地只新增设计文档，不修改业务代码、数据库、消息主题、API 路由、Redis Key、生产配置或生产流量。

## 4. 关键原则

1. 一个数据域只能有明确的事实源；门户 Redis、ES 索引和 Iceberg Gold 不可互相冒充事实源。
2. 原始事件必须保留来源主键、业务时间、接收时间、原始载荷、Schema 版本和处理血缘；不可只保存最终轨迹或聚合结果。
3. 当前 Flink 轨迹链路与新湖仓归档链路故障隔离；湖仓写入迟滞不能阻塞在线轨迹、GaussDB 事实写入或 Portal 查询。
4. 同步语义按 source/table/key 定义；不得把不同来源的 LSN、outbox ID、业务 ID 当成可比较的全局版本。
5. 车牌、位置、设备和组织权限属于安全敏感数据；使用受控 HMAC 标识、加密、行级授权和审计。
6. 迁移以现有 API 兼容、同口径对账、灰度、回滚为先；不做一次性推倒重写。
7. 性能数字必须来自明确数据集、机器规格、软件版本和可复现实验；规划假设不得标为生产实测。

## 5. 必须先决策的业务口径

- `trailtype` 当前文档出现不同解释：入口/出口完整性与跨省/同省分类不能共用一个枚举。必须拆分语义并由业务确认旧字段映射。
- `direction` 同时可能表达道路上/下行与收费站进/出；统一事件模型必须拆成 `travelDirection` 与 `passageDirection`。
- 车牌标准化、颜色码、临牌、无牌车、跨来源关联算法需统一并形成可测试契约。
- 门架、收费站、省界、称重点、服务区等业务编码要有主数据所有者和有效期规则。
- 每日/小时流量、车辆数、收费额、OD、跨日去重和异常车辆口径要有指标字典；不可将跨日 HLL 近似数误当精确 distinct。
- GPS 坐标需保存原坐标系，并明确 WGS84/GCJ02/BD09 的转换责任与精度。
- 数据保留期、车牌明文查看权限、图片/视频引用保留期、跨域共享与审计必须由业务及合规确认。

## 6. 变更与验收门禁

本 Spec 的状态是设计稿。进入生产实施前，必须完成：

- [ ] 三仓代码基线与生产部署版本重新核验。
- [ ] 门架、收费站、收费流水、省界称重、服务区、定位、交通事件等来源清单及数据所有者签字。
- [ ] 对 `trailtype`、方向、车牌规范化、迟到修订、入口出口关联形成 ADR 并通过行为测试。
- [ ] 目标 GaussDB 的 CDC/logical decoding 能力探测；不能支持时确认 Outbox 或 API 增量提取替代路径。
- [ ] OBS/S3、Iceberg Catalog、Flink/Spark、Trino 的目标版本、HA、备份、容量和成本完成 POC。
- [ ] API 契约、Portal Redis 兼容结构、鉴权与机构数据范围通过契约测试。
- [ ] 新旧数据双轨核对达到验收阈值，具备灰度开关和一键回滚。
- [ ] 安全凭据完成轮换，敏感字段分级、脱敏、授权、审计和保留期完成评审。

## 7. 本文不承诺的事项

- 不宣称 Iceberg、OBS、Trino 或 StarRocks 已经在现网部署。
- 不宣称当前 Kafka/Flink 作业已经把全部来源写入 Iceberg。
- 不宣称 `digital-brain-portal` 当前生产服务仍运行在 dev 分支对应的配置上。
- 不把 800万～1,000万条/日、2,000万～3,000万高峰、5,000～10,000条/秒等规划数写成现网实测；它们只作为压测场景候选，须由真实采集统计修订。
- 不把测试环境 PostgreSQL 或兼容方言的压测结果直接外推为 GaussDB 生产性能。

## 8. 代码与设计基线链接

- [digital-brain-portal dev](https://github.com/kai-cn/digital-brain-portal/tree/dev)
- [car-monit-backend master](https://github.com/kai-cn/car-monit-backend/tree/master)
- [car-monit-api iot-flink-deepseek](https://github.com/kai-cn/car-monit-api/tree/iot-flink-deepseek)
- [Flink 架构评审与实现决策](../flink/00-架构评审与实现决策.md)
- [Flink 数据契约与轨迹点格式](../flink/01-数据契约与轨迹点格式.md)
- [CDC 与 ES 一致性设计 Spec](../flink/10-CDC与ES一致性-架构设计与开发Spec.md)
- [8亿级大表查询设计](../8亿级大表查询架构设计与落地方案.md)
- [Backend V3 决策记录](https://github.com/kai-cn/car-monit-backend/blob/master/docs/decisions-v3.md)