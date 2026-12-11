# 数字大脑 × 车辆监测 × 湖仓一体：统一架构与迁移 Spec（v1.0）

- 文档版本：**v1.0**
- 日期：2026-12-11
- 文档类型：生产级总体架构、数据契约、接口迁移、部署验收、决策记录
- 主维护仓库：`kai-cn/car-monit-api`
- 文档分支：`docs/unified-digital-brain-lakehouse-spec`
- 基线分支：`iot-flink-deepseek`
- 基线提交：`7abd157ac986c57bb3706856341e5648993d9a97`
- 设计输入：江西省高速一体化平台；平时日均 **1,000 万**条、峰值日 **1 亿**条抓拍流水；图片日均 **3,000 万**张、日增 **TB 级**、滚动 **PB 级**
- 状态：**架构基线（Architecture Baseline）**。架构缺陷已按 [08 决策记录](./08-对抗审核缺陷修复决策记录.md) 关闭；生产实施仍需现场能力验证与业务/安全签字（见 §7）

> **范围澄清（P3-02）**：本文的“三仓”指 **As-Is 已存在的** `digital-brain-portal`、`car-monit-backend`、`car-monit-api`；**湖仓平台是 To-Be 新增系统，当前无代码仓库、无部署证据**。本 Spec 设计的是“三仓 + 湖仓”的四系统协作，不是“三个仓库合并”，也不宣称湖仓已存在。

---

## 1. 一句话架构决策

**Portal 负责门户/大屏/展示与业务管理；Backend 负责管理端、权限、业务编排与本地业务库；API 是车辆流水、轨迹、检索、导出与在线指标的唯一入口；独立湖仓平台保存可追溯的历史原始数据、标准事实与分析指标。**

- **在线热窗口**：GaussDB 保存抓拍 7 天、收费/轨迹 90 天，承担事务与精确详情。
- **在线服务层**：StarRocks 保存 90 天瘦身明细 + 全量 Gold，承担大屏与列表/聚合。
- **检索投影**：ES 只保留 90 天模糊/多条件检索，可重建。
- **历史权威**：OBS + Iceberg Bronze/Silver/Gold，自 `bronze_start_at` 起为原始事件权威。
- **图片**：OBS 内容寻址 + 生命周期分层；元数据入湖；对外只发短时签名 URL。
- **禁止**：Portal/Backend 直连 GaussDB、ES、Kafka、Iceberg、Trino、StarRocks、OBS。

---

## 2. 文档索引

| 文档 | 解决的问题 | 主要读者 |
|---|---|---|
| [01-总体架构设计](./01-总体架构设计.md) | 量级、边界、目标拓扑、权威矩阵、存储/检索路由、故障域、降级阶梯 | 架构师、平台、运维、DBA |
| [02-统一事件模型与湖仓数据契约](./02-统一事件模型与湖仓数据契约.md) | 信封、8 类来源、双键、修订流、Silver/Gold、Iceberg 布局、DQ | 数据研发、Flink、湖仓、治理 |
| [03-digital-brain-portal接口迁移Spec](./03-digital-brain-portal接口迁移Spec.md) | 身份桥、452 端点处置、Metrics API、旧路由冻结、Redis 白名单、Backend 迁移 | Portal、Backend、API |
| [04-生产部署安全与验收Spec](./04-生产部署安全与验收Spec.md) | 部署域、网络、BOM、SLO/QPS、监控、安全、保留、测试、灾备、验收 | 运维、安全、测试、项目 |
| [05-ADR与待决事项](./05-ADR与待决事项.md) | 22 条 ADR、20 项 OPEN 的默认决策与关闭证据、风险、工作包 | 决策人、技术负责人 |
| [06-湖仓存储与图片对象方案](./06-湖仓存储与图片对象方案.md) | OBS 键布局、内容寻址、生命周期、签名访问、对账、PB 成本 | 平台、存储、安全 |
| [07-容量模型与成本基线](./07-容量模型与成本基线.md) | 1,000 万/1 亿条日、PB 图片的容量 BOM、成本、压测矩阵 | 架构、采购、财务 |
| [08-对抗审核缺陷修复决策记录](./08-对抗审核缺陷修复决策记录.md) | **逐条回应 6 P0 / 11 P1 / 16 P2-P3 / 圆桌新增 / R4 不一致** | 评审人、项目组 |
| [09-行业对标与选型依据](./09-行业对标与选型依据.md) | 省级高速亿级流水、千亿级湖仓、StarRocks、视频云联网对标 | 架构、技术评审 |
| [10-实施路线与迁移Runbook](./10-实施路线与迁移Runbook.md) | 双轨计划、阶段门禁、域级 Runbook、M5/M5-B 退出、回滚 | 项目经理、各团队 |

### 2.1 附录（可机读产物）

| 附录 | 内容 | 用途 |
|---|---|---|
| [A-接口迁移矩阵说明](./appendix/A-Portal接口迁移矩阵说明.md) / [CSV](./appendix/A-Portal接口迁移矩阵.csv) | **452 行**端点处置 | 排期、灰度、CI 门禁 |
| [B-字段映射与兼容矩阵](./appendix/B-字段映射与兼容矩阵.csv) | 52 条字段映射 | 开发、契约测试 |
| [C-指标注册表](./appendix/C-指标注册表.csv) | 35 个指标口径/阈值/状态 | 指标签字、双跑 |
| [D-来源注册表](./appendix/D-来源注册表.json) | 12 个来源的机器可读定义 | CI 生成 Schema/样本 |
| [E-核心DDL](./appendix/E-核心DDL.sql) | Bronze/审计/起点/缺口/修订/选主/导出/图片 | 建表、评审 |
| [F-Portal Metrics OpenAPI](./appendix/F-portal-metrics-openapi.yaml) | 10 端点完整契约 | 联调、Mock、契约测试 |
| [G-数据保留与PII矩阵](./appendix/G-数据保留与PII矩阵.csv) | 22 类数据保留/分级/删除 | 合规签字 |
| [H-Provider Catalog](./appendix/H-Provider-Catalog.csv) | 16 个外部系统 | 依赖治理、SLA |

### 2.2 历史审核材料（保留，不修改）

- [独立审核报告](./reviews/2026-12-10-independent-review.md)
- [圆桌共识 v0.2.2](./reviews/roundtable/final/consensus.md)
- [架构 v0.2.2](./reviews/roundtable/final/architecture-v0.2.md) / [Spec v0.2.2](./reviews/roundtable/final/spec-v0.2.md)
- [证据索引](./reviews/evidence/EVIDENCE-INDEX.md)

### 2.3 工程化产物（v1.0 基线配套，非签署依赖）

文档里的约定若不能被执行，就只是建议。以下产物把约定变成 CI 门禁与可运行工具，
**不依赖任何待签事项即可落地**：

| 产物 | 位置 | 作用 |
|---|---|---|
| 工具链 | [tools/unified-platform](../../tools/unified-platform/README.md) | 一致性门禁、契约生成、事件校验、双跑比对、Bronze 对账、迁移集生成 |
| 事件契约 | [contracts/unified-platform](../../contracts/unified-platform/README.md) | 12 个来源的 JSON Schema + golden 样本（由注册表单向生成） |
| 迁移集 | [deploy/sql/unified-platform](../../deploy/sql/unified-platform/README.md) | 附录 E 按引擎拆分为 `ctl/`（PostgreSQL）与 `lake/`（Iceberg） |
| CI 门禁 | `.github/workflows/unified-platform-spec.yml` | 汇总为单一检查 `Unified Platform Gate` |

门禁覆盖：链接、版本头、ADR/OPEN 编号、452 矩阵全列非空、附录交叉引用、
README 规模声明、Mermaid 结构、机读附录可解析、DDL 表清单、指标阈值规则、
迁移集与 DDL 一致（C01–C12）。

> 工具链自带 58 个测试用例，其中一半是**故意改坏文档**后断言门禁报错——
> 只验证"通过"的门禁等于没有门禁。

---

## 3. 关键原则

1. **一个数据域一个事实源**：在线热窗口、湖仓历史、ES 投影、Redis 缓存、StarRocks 读模型不可互相冒充。
2. **原始事件必须可追溯**：来源主键、业务时间、接收时间、原始载荷、Schema 版本、处理血缘；不只保存最终轨迹。
3. **在线与归档故障隔离**：湖仓写入迟滞不阻塞在线轨迹、GaussDB 事实写入或 Portal 查询。
4. **同步语义按 source/table/key 定义**：不同来源的 LSN、Outbox ID、业务 ID 不可比较。
5. **车牌/位置/图片是敏感数据**：在线 `plateGroupKey`、湖仓 `plateToken`、KMS 版本、行级授权、导出审计。
6. **迁移以兼容、对账、灰度、回滚为先**：不做一次性推倒重写。
7. **性能数字必须有数据集/规格/版本/命令**：规划假设不得标为生产实测。
8. **失败不得伪装成空结果**：降级必须带 `asOf/source/degraded`。

---

## 4. 与 v0.1 的核心变化

| # | 主题 | v0.1 | v1.0 |
|---|---|---|---|
| 1 | 量级 | 800 万～3,000 万/日 | 1,000 万常态 / 1 亿峰值 / 5 万条/s |
| 2 | 权威 | GaussDB 为在线 SoR | 按域权威矩阵：热窗口 + 湖仓历史权威 |
| 3 | 服务层 | 无 | StarRocks（90d 明细 + 全量 Gold） |
| 4 | 检索 | ES 宽范围 | ES 仅 90d；历史异步 |
| 5 | 归档 | 未处置 DB 归档 | Bronze 唯一权威；禁止 DB 回填 |
| 6 | 车牌 | HMAC 替换 | 双键：在线不变，湖仓 token |
| 7 | 修订 | 改在线链路 | 独立修订流；在线 append-only |
| 8 | 身份/导出 | 描述 | UUM→BFF JWT→API JWKS；approvalToken |
| 9 | 调度 | 未定义 | DB lock + epoch fencing |
| 10 | 覆盖 | 13 行矩阵 | 452 行全量矩阵 |
| 11 | 图片 | 只存 URI | 内容寻址 + 生命周期 + 元数据入湖 |
| 12 | 成本 | 无 | 容量 BOM + 成本 + 单位经济 |

---

## 5. 必须先决策的业务口径（仍未签字项）

以下不是“架构没想清楚”，而是**必须由业务/安全签字**的口径；未签字时按默认决策执行并保持阻断：

- `trailtype`：保留旧字段，新增 `completionStatus`/`routeScope`；旧字段按 `TrailTypePolicy` 映射（OPEN-007）。
- `direction`：拆 `travelDirection`/`passageDirection`，逐源映射（已定，待样本确认）。
- 车牌：`plateToken` 是否跨机构统一 key（OPEN-008）。
- 保留期：抓拍/收费/轨迹 3 年、图片 1 年 + 5% 3 年（OPEN-009，ADR-021）。
- `pre_bronze_gap` 可接受性（OPEN-017）。
- 服务区 `31.04/1.84/3.06` 硬编码指标（`BLOCKED_BUSINESS`）。
- `M5-B`：逃费/稽核/收入/预警继续由 Backend 提供（OPEN-019）。
- RTO/RPO 与成本（OPEN-016）。

---

## 6. 变更与验收门禁

进入生产实施前必须完成：

- [ ] 三仓生产版本/配置/数据源重新核验（OPEN-001）。
- [ ] 452 端点矩阵 100% 处置码，CI 空值 0（MVE-8）。
- [ ] 事件契约、双键、修订流、字段映射通过 golden（MVE-1/2）。
- [ ] 身份桥与 8 类越权测试通过（MVE-7）。
- [ ] 导出审批与 introspection 通过（MVE-3）。
- [ ] 调度 fencing 通过（MVE-5）。
- [ ] ES 五步门禁 + `REBUILD` + `payloadHash` 通过（MVE-6）。
- [ ] Bronze offset 全覆盖对账 + `pre_bronze_gap` 签字（MVE-11）。
- [ ] 图片生命周期/对账/删除审计通过（MVE-9）。
- [ ] 容量压测 T1–T12 达标（MVE-10）。
- [ ] 业务指标、PII/保留、RTO/RPO、成本签字。
- [ ] 公开仓库凭据轮换 + Secret Scan 门禁。

---

## 7. 本文不承诺的事项

- 不宣称 Iceberg、StarRocks、Trino、Kafka 分层存储已在现网部署。
- 不宣称当前 Kafka/Flink 已把全部来源写入 Bronze。
- 不宣称 `digital-brain-portal` 生产运行在 `dev` 快照配置上。
- 不把 1,000 万/1 亿条/日、5 万条/s、P95 指标写成现网实测。
- 不把测试环境 PostgreSQL/openGauss 结果外推为目标数据库生产性能。
- 不承诺 `ods_raw_event_archive` 能补齐 `pre_bronze_gap`。
- 不承诺 PB 图片全量跨区域复制。

---

## 8. 版本历史与签署

### 8.1 版本历史

| 版本 | 日期 | 变更 | 作者 |
|---|---|---|---|
| v0.1 | 2026-12-10 | 初版 01–05 | 架构组 |
| v0.2.2 | 2026-12-10 | 圆桌修订 R3-1～R3-6 | A/B/C 三方 |
| **v1.0** | **2026-12-11** | 量级升级、权威模型、StarRocks、图片方案、身份/导出/调度、452 矩阵、ADR/决策记录 | 架构组 |

### 8.2 签署（待填）

| 角色 | 签署内容 | 状态 |
|---|---|---|
| Portal 技术负责人 | 生产版本、模块边界、Redis Key、页面指标 | 待签 |
| Backend 技术负责人 | 调用方、权限、灰度、`M5-B` | 待签 |
| API/车辆数据负责人 | 事件源、轨迹、SoR、CDC/Outbox | 待签 |
| 湖仓平台负责人 | OBS/Catalog/Iceberg/StarRocks/Trino、容量、灾备 | 待签 |
| DBA/厂商 | 逻辑解码、分区/索引、备份、HA | 待签 |
| 业务指标 Owner | 流量/收费/服务区/事件/设备口径 | 待签 |
| 安全与合规 | 车牌 HMAC、保留期、导出、跨机构、图片 | 待签 |

---

## 9. 可执行基线

| 入口 | 说明 |
|---|---|
| [car-monit-lakehouse](../../car-monit-lakehouse/README.md) | Bronze 归档基座服务：Kafka → 契约校验 → PII 保护 → Iceberg Bronze，含本地 E2E、压测、K8s 部署物与验证证据 |
| [交接文档](../../car-monit-lakehouse/HANDOFF.md) | 默认决策、已知边界、复现命令与交付状态 |
| [工具链](../../tools/unified-platform/README.md) | 契约生成、JCS、spec lint、对账、ES 切换的可执行门禁 |

## 10. 代码与设计基线链接

- [digital-brain-portal dev](https://github.com/kai-cn/digital-brain-portal/tree/dev)
- [car-monit-backend master](https://github.com/kai-cn/car-monit-backend/tree/master)
- [car-monit-api iot-flink-deepseek](https://github.com/kai-cn/car-monit-api/tree/iot-flink-deepseek)
- [v3 查询架构](../architecture-traffic-query-design.md)
- [Flink 架构评审](../flink/00-架构评审与实现决策.md)
- [Flink 数据契约](../flink/01-数据契约与轨迹点格式.md)
- [CDC 与 ES 一致性](../flink/10-CDC与ES一致性-架构设计与开发Spec.md)
- [8 亿级大表查询设计](../8亿级大表查询架构设计与落地方案.md)
- [Backend V3 决策](https://github.com/kai-cn/car-monit-backend/blob/master/docs/decisions-v3.md)
