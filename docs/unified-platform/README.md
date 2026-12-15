# 江西省高速一体化监控平台 · 统一架构基线（v1.4）

- 文档版本：**v1.4**（目标库校准；上一版 v1.3 合并基线）
- 日期：2026-12-12
- 文档类型：总体架构、数据契约、接口迁移、数据库与对象存储设计、容量成本、部署验收、决策记录
- 主维护仓库：`kai-cn/car-monit-api`
- **基线分支：`docs/unified-lakehouse-v1`**（本分支；由 `iot-flink-deepseek` + `docs/unified-digital-brain-lakehouse-spec` + `docs/unified-lakehouse-v1` 合并而成）
- 设计输入：平时日均 **1,000 万**条、峰值日 **1 亿**条抓拍流水；图片日均 **3,000 万**张、日增 TB 级、滚动 PB 级
- 状态：**可开工的架构基线**。v1.3 的 21 条架构缺陷与 v1.4 的 12 条方言缺陷均已按 [v1.4 决策记录](./reviews/v1.4-dialect/02-决策记录.md) 关闭；生产实施仍需现场能力验证与业务/安全签字（见 §6）

---

## 1. 基线声明（先读这一节）

本仓库此前存在两条并行的"v1.0"谱系，口径互相冲突（openGauss 7 天 vs 3 天、ES 90 天 vs 7 天、成本 264 万 vs 359 万）。v1.3 起**只保留一条基线**，规则如下：

| 主题 | 唯一权威 | 说明 |
|---|---|---|
| 总体架构、存储分层、保留期、容量、成本、SLO、版本基线 | **[v1.0/ 文档集](./v1.0/00-README.md)（内容版本 v1.4）** | 本分支唯一架构基线；顶层 `01-10` 与 `v1.0/` 冲突时以 `v1.0/` 为准 |
| 接口迁移矩阵（452 端点）、Portal 迁移 | [appendix/A](./appendix/A-Portal接口迁移矩阵说明.md) + [03-digital-brain-portal接口迁移Spec](./spec-legacy/03-digital-brain-portal接口迁移Spec.md) | spec 谱系产物，仍有效；架构结论不沿用 |
| 事件契约（JSON Schema / golden 样本） | [contracts/unified-platform](../../contracts/unified-platform/README.md) | 由来源注册表单向生成，CI 校验 |
| 保留期与容量输入 | [model/platform-model.yaml](./model/platform-model.yaml) | **单一事实源**：DDL/文档/成本全部由它渲染与校验 |
| Bronze 归档实现 | [car-monit-lakehouse](../../car-monit-lakehouse/README.md) | Kafka → 契约校验 → PII → Iceberg Bronze |
| 审查证据链 | [reviews/](./reviews/) | v1.2 对抗审核 + v1.3 复审 + v1.4 目标库校准，全部保留不改写 |

顶层 `01-10` 是 2026-12-10 的 spec 谱系，保留作为接口矩阵、契约与工具链的来源；其架构、保留期、容量与成本口径**已被 v1.3 取代**，每篇文首均有谱系声明。

**2026-12-11 目录收敛**：为避免新人先读到旧口径，`01-10` 已整体迁入 [`spec-legacy/`](./spec-legacy/README.md)，与 `v1.0/` 在目录上彻底分开。迁移只改位置、不改内容，`spec_lint` 对本目录的检查强度不变（C01/C02/C03/C04/C08 仍逐篇生效）。

```text
docs/unified-platform/
├── README.md          ← 你在这里：基线入口、冲突裁决规则、验收门禁
├── v1.0/              ← 唯一架构基线（内容版本 v1.4），00–14 篇
├── spec-legacy/       ← 2026-12-10 的 spec 谱系（01–10），已冻结
├── appendix/          ← A–H 附录，仍有效（452 矩阵、契约来源、DDL、指标注册表）
├── model/             ← platform-model.yaml，容量/成本/保留期单一事实源
└── reviews/           ← v1.2 对抗审核、v1.3 复审、v1.4 目标库校准，只增不改
```

**读哪个目录**：要动手做，读 `v1.0/`；要查接口矩阵或契约从哪来，读 `appendix/`；只有追溯"当初为什么这么定"才进 `spec-legacy/`。

---

## 2. 一句话架构决策

**Portal 负责门户/大屏/展示与业务管理；Backend 负责管理端、权限、业务编排；API 是车辆流水、轨迹、检索、导出与在线指标的唯一入口；独立湖仓平台保存可追溯的历史原始数据、标准事实与分析指标。**

- **在线热窗口**：openGauss 7 保留抓拍流水 **3 天**（可配 1–7），承担事务、精确详情与 Outbox。
- **检索投影**：ES 保留 **7 天**（可配 7–30）车牌包含式模糊与宽范围列表，可重建。
- **服务层**：StarRocks 保留 **90 天明细 + 13 个月聚合**，承担大屏、列表、聚合与导出。
- **历史权威**：OBS + Iceberg Bronze/Silver/Gold，自 `bronze_start_at` 起为原始事件权威，保留 3 年+。
- **图片**：OBS 单对象/张 + 预生成缩略图 + 生命周期分层；元数据按月分区，在线只留 90 天，历史入湖。
- **禁止**：Portal/Backend 直连 openGauss 7、ES、Kafka、Iceberg、Trino、StarRocks、OBS。

## 3. 文档索引（v1.4 基线）

| 文档 | 解决的问题 |
|---|---|
| [00-README](./v1.0/00-README.md) | 基线说明、阅读顺序、18 个数据服务端点、权威源表 |
| [01-概要设计](./v1.0/01-概要设计.md) | 业务目标、量级差距、容量模型、总体架构、选型、部署、SLO、成本概览 |
| [02-详细设计](./v1.0/02-详细设计.md) | 端到端时序、Kafka、接入标准化、Flink 在线/湖仓、Gold、服务层、查询路由、导出、轨迹、媒体、重算、容灾 |
| [03-数据库设计](./v1.0/03-数据库设计.md) | openGauss 7/Iceberg/StarRocks/ES/Redis 数据模型与 DDL 说明、分区与保留 |
| [04-接口设计](./v1.0/04-接口设计.md) | 18 个对外端点 + 内部端点、鉴权、分页、错误码、导出审批 |
| [05-对象存储与图片方案](./v1.0/05-对象存储与图片方案.md) | Key 布局、上传/读取、缩略图、生命周期、WORM、PB 成本、存量迁移 |
| [06-测试方案](./v1.0/06-测试方案.md) | 单测/契约/压测/对账/故障注入/验收矩阵 |
| [07-落地实施方案](./v1.0/07-落地实施方案.md) | 46 周计划、工作包、人日、门禁 |
| [08-容量与成本测算](./v1.0/08-容量与成本测算.md) | 存储/计算 BOM、三场景成本、TCO、敏感性 |
| [09-指标字典与口径](./v1.0/09-指标字典与口径.md) | 35 个指标定义、口径、精度、迟到与重算规则 |
| [10-行业对标与规模验证](./v1.0/10-行业对标与规模验证.md) | 省级高速亿级流水/千亿级湖仓/图片云联网对标 |
| [11-架构复核与决策记录](./v1.0/11-架构复核与决策记录.md) | ADR-024～ADR-040、v1.1 复核结论 |
| [12-v3架构演进与兼容迁移](./v1.0/12-v3架构演进与兼容迁移.md) | v3 兼容层、回灌双读、读写切换、回滚分级 |
| [13-生产就绪与运行设计](./v1.0/13-生产就绪与运行设计.md) | 七个就绪条件、水位、FMEA、Runbook、演练、Go-Live |
| [14-版本基线与镜像清单](./v1.0/14-版本基线与镜像清单.md) | **版本唯一事实源**：openGauss 7 / PG 18 / Kafka 4.4 / ES 9.5.7 / Redis 8.2 / Flink 2.2.1 |
| [15-工程决策记录](./v1.0/15-工程决策记录.md) | **ADR-062～071**：契约运行时跨 reactor 复用、迁移编号生成器独占、谱系目录分离、缩略图契约、**物理主键与业务幂等键分离** |
| [18-主键与分布式ID设计](./v1.0/18-主键与分布式ID设计.md) | 物理主键 `event_seq`（雪花 ID）与业务幂等键 `event_id` 分离、分区表复合主键、UUIDv7 兼容路径、迁移步骤与 worker_id 分配 |
| [SQL/OpenAPI](./v1.0/sql/) | 可执行 DDL、ES mapping、Redis Key、Lakehouse OpenAPI |

### 3.1 本轮审查与决策

| 文档 | 内容 |
|---|---|
| [2026-12-13 实现盘点与偏差说明](./reviews/2026-12-13-实现盘点与偏差说明.md) | 全仓代码 vs 设计盘点：落地证据、**10 条偏差**、优先级（偏差 6 已修复） |
| [00-审查说明（v1.4）](./reviews/v1.4-dialect/00-审查说明.md) | 目标库校准：为什么 PG16 通过不等于 openGauss 通过 |
| [01-缺陷清单（v1.4）](./reviews/v1.4-dialect/01-缺陷清单.md) | **D-22～D-33**：openGauss 7 实跑发现的 12 条方言/版本缺陷 |
| [00-审查章程（v1.3）](./reviews/v1.3-audit/00-审查章程.md) | 复审范围、方法、证据要求、与 v1.2 的关系 |
| [01-缺陷清单](./reviews/v1.3-audit/01-缺陷清单.md) | **D-01～D-21**：分级、证据、根因、修复位置、验证方式 |
| [02-决策记录](./reviews/v1.3-audit/02-决策记录.md) | **ADR-042～ADR-057**：选项、取舍、后果、复核条件 |
| [03-复算与验证报告](./reviews/v1.3-audit/03-复算与验证报告.md) | 容量/成本复算、DDL 实跑、门禁输出、未闭环项 |

## 4. 关键原则

1. **一个数据域一个事实源**：openGauss 7（在线 SoR）、Iceberg（历史资产）、ES/StarRocks/Redis（可重建投影）不可互相冒充。
2. **原始事件可追溯**：来源主键、业务时间、接收时间、原始载荷、Schema 版本、处理血缘；不只保存最终轨迹。
3. **在线与归档故障隔离**：湖仓写入迟滞不阻塞在线轨迹、openGauss 7 事实写入或 Portal 查询。
4. **同步语义按 source/table/key 定义**：不同来源的 LSN、Outbox ID、业务 ID 不可比较。
5. **车牌/位置/图片是敏感数据**：在线 `plateKey`（HMAC+keyVersion）、湖仓 token、行级授权、导出审计。
6. **迁移以兼容、对账、灰度、回滚为先**：不做一次性推倒重写。
7. **数字必须可复算**：容量、成本、保留期由 [model/platform-model.yaml](./model/platform-model.yaml) 驱动，CI 对拍；禁止裸数字。
8. **失败不得伪装成空结果**：降级必须带 `asOf/source/degraded`。

## 5. 必须先决策的业务口径（未签字项）

- `trailtype`：保留旧字段，新增 `completionStatus`/`routeScope`；旧字段按 `TrailTypePolicy` 映射。
- `direction`：拆 `travelDirection`/`passageDirection`，逐源映射。
- 车牌：`plateKey` 是否跨机构统一 key。
- 保留期：结构化 3 年、图片 90 天滚动 + 重点 1 年 + 证据 3 年（成本价签见 08 §7.3）。
- `pre_bronze_gap` 可接受性。
- 服务区 `31.04/1.84/3.06` 硬编码指标。
- RTO/RPO 与机房级灾备预算（v1.3 已把"机房级 RTO 4h"降级为待签字项，见 ADR-053）。

## 6. 变更与验收门禁

> **勾选规则（2026-12-14 明确）**：只有**三方签字完成**才勾 `[x]`。机器证据通过但未签字的，
> 保持 `[ ]`，逐项状态见 [`v1.0/17-GoLive清单与变更单.md`](v1.0/17-GoLive清单与变更单.md)。
> 当前：**11 项中 8 项机器证据已过（待签字）、2 项待签字、1 项待现网**——
> 所以这里看上去全是空框，不代表没做。直接看 17 号文档的「状态」列。

- [ ] 三仓生产版本/配置/数据源重新核验。
- [ ] 452 端点矩阵 100% 处置码，CI 空值 0。
- [ ] 事件契约、双键、修订流、字段映射通过 golden。
- [ ] 身份桥与 8 类越权测试通过。
- [ ] 导出审批与 introspection 通过。
- [ ] ES 五步门禁 + `REBUILD` + `payloadHash` 通过。
- [ ] Bronze offset 全覆盖对账 + `pre_bronze_gap` 签字。
- [ ] 图片生命周期/对账/删除审计通过。
- [ ] 容量压测 T1–T12 达标（含 5,000/s 突发、1 亿/日连续 30 天）。
- [ ] 业务指标、PII/保留、RTO/RPO、成本签字。
- [ ] 公开仓库凭据轮换 + Secret Scan 门禁。

## 7. 本文不承诺的事项

- 不宣称 Iceberg、StarRocks、Trino、Kafka 分层存储已在现网部署。
- 不宣称当前 Kafka/Flink 已把全部来源写入 Bronze。
- 不宣称 `digital-brain-portal` 生产运行在 `dev` 快照配置上。
- 不把 1,000 万/1 亿条/日、5,000/s、P95 指标写成现网实测。
- 不把测试环境 PostgreSQL/openGauss 结果外推为目标数据库生产性能。
- 不承诺机房级双活；同城灾备需单独立项（ADR-053）。

## 8. 版本历史

| 版本 | 日期 | 变更 |
|---|---|---|
| v0.1 | 2026-12-10 | 初版 01–05 |
| v0.2.2 | 2026-12-10 | 圆桌修订 R3-1～R3-6 |
| v1.0-spec | 2026-12-11 | spec 谱系：452 矩阵、契约、工具链、Bronze 服务 |
| v1.2 | 2026-12-11 | 对抗审核 65 条闭环（3 审查员 × 3 轮；`reviews/v1.2-adversarial/变更台账.md` 实为 65 条，此前文档头写 68 条，已在本行更正） |
| **v1.3** | **2026-12-12** | **三分支合并 + 21 条残留缺陷修复 + 容量模型单一事实源 + DDL 实跑验证** |
| **v1.4** | **2026-12-12** | **目标库校准：openGauss 7 实跑修 12 条方言缺陷；ADR-058～061** |
| **v1.4-eng** | **2026-12-11** | **工程落地前置：谱系目录分离（ADR-064）、契约运行时接线（ADR-062）、迁移编号生成器独占（ADR-063）、写域表** |

## 9. 可执行基线

| 入口 | 说明 |
|---|---|
| [car-monit-lakehouse](../../car-monit-lakehouse/README.md) | Bronze 归档基座服务：Kafka → 契约校验 → PII → Iceberg Bronze |
| [unified-contract](../../unified-contract/README.md) | 统一契约运行时（Java 21 字节码 / 零依赖），供 API 与 Flink 共用一份 `payloadHash` |
| [flink-trail-archive](../../car-monit-flink/flink-trail-archive/README.md) | Bronze 归档作业（Flink），与基座服务同表同位点语义 |
| [工具链](../../tools/unified-platform/README.md) | 契约生成、JCS、spec lint、对账、ES 切换、容量模型复算 |
| [容量模型](./model/platform-model.yaml) | 保留期/容量/成本输入的唯一事实源 |
| [写域表](./write-domains.md) | 并行开发的独占边界；配套 [CODEOWNERS](../../.github/CODEOWNERS) |
| [迁移编号规则](../../deploy/sql/unified-platform/NUMBERING.md) | 为什么不能手写 SQL、加表的唯一通道 |
| [CI 门禁](../../.github/workflows/unified-platform-spec.yml) | 汇总为单一检查 `Unified Platform Gate` |
