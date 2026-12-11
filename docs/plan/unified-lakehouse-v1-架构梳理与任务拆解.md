# 统一湖仓基线 v1.4 · 架构演进梳理与并行开发任务拆解

> 分析对象：`kai-cn/car-monit-api` @ `docs/unified-lakehouse-v1`  
> HEAD：`9cb26776`（999 commits）｜分析日期：2026-12-11  
> 结论前置：**设计基线已可开工（spec 门禁全绿），但代码侧只有工具链与 Bronze 基座落地；P0 的 7 项全部未开工，其中 6 项在骨架就位后可立即并行。**

> **更新（2026-12-11 晚）**
> - **T-00 已完成**，见 [`T-00-完成报告.md`](./T-00-完成报告.md)；谱系清理（原 T-23 的目录部分）一并做完。
> - **T-04 更正**：`ctl.leader_epoch` 已存在于基线迁移，**不需要新建 `V2__leader_epoch.sql`**。
> - **T-08 更正**：`POST /api/v3/es/activate` 已存在，但语义是"查询引擎切换"而非"索引别名切换"；且 `service/v3/es/` 下有 5 个生产类，T-08 的独占域是子包 `cutover/`。
> - 新增 ADR-062～064 记录上述工程决策。



---

## 0. 先纠正一个地址

你给的 `https://github.com/kai-cn/docs/unified-lakehouse-v1` 不存在。实测：

| 探测项                                                  | 结果                                                             |
| ---------------------------------------------------- | -------------------------------------------------------------- |
| `github.com/kai-cn/docs`                             | **404**（`kai-cn` 账号存在，公开仓库 9 个，无 `docs`）                       |
| `docs` 仓的 `main`/`master`/`unified-lakehouse-v1` 分支页 | 全部 404                                                         |
| 实际位置                                                 | **`kai-cn/car-monit-api`**，分支名 **`docs/unified-lakehouse-v1`** |

已用你提供的 PAT 克隆到 `/workspace/repo`。令牌通过 `http.extraheader` 单次注入，**未写入 `.git/config`**（`git remote -v` 为干净 HTTPS 地址）。

同仓另有 `docs/unified-digital-brain-lakehouse-spec` 分支，是 v1.3 合并的三个来源之一。

---

## 1. 这个仓库实际是什么

不是纯文档仓，是「**一个多语言 API 仓 + 一套湖仓架构基线 + 一套可执行门禁 + 一个 Bronze 基座服务**」的混合体：

| 组成          | 路径                                                 | 规模                                 | 说明                                                                                                                                                           |
| ----------- | -------------------------------------------------- | ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 架构基线文档集     | `docs/unified-platform/`                           | 67 MB                              | v1.4 主体：`v1.0/` 14 篇 + 顶层 `01–10` spec 谱系 + 附录 A–H + `reviews/` 四轮审查                                                                                         |
| 契约产物        | `contracts/unified-platform/`                      | 29 个产物                             | 12 来源 × JSON Schema + golden 样本，由注册表单向生成                                                                                                                     |
| 工程化门禁       | `tools/unified-platform/`                          | 13 个脚本 + 58 用例                     | spec_lint / jcs / gen_contracts / validate_events / metric_diff / reconcile_bronze / gen_migrations / es_cutover / model_check / ddl_harness / version_check |
| Bronze 基座服务 | `car-monit-lakehouse/`                             | 24 模块 + 156 用例                     | Python + PyIceberg，Kafka → 契约校验 → PII → Iceberg Bronze                                                                                                       |
| 生产 API      | `pro-business-api/`                                | 29 个 Controller                    | Java/RuoYi，唯一生产实现（ADR-012）                                                                                                                                   |
| 流处理         | `car-monit-flink/`                                 | 6 个 Maven 模块                       | Flink 2.2.1，5 个 Sink 已迁 Sink V2                                                                                                                              |
| 多语言 parity  | `car-monit-api-{go,python,cpp,rust,csharp,kotlin}` | 70 MB / 7.5 MB / 2.4 MB / 2.2 MB … | 仅行为兼容验证，默认不部署                                                                                                                                                |

**规模指标（`spec_lint` 实测输出）**：452 个端点（`KEEP 112 / OUT_OF_SCOPE 153 / MIGRATE 66 / ADAPT 121`）、12 个来源、12 类事件、11 张 DDL 表、35 条指标规则、6 张 Mermaid 图、61 条 ADR、20 条 OPEN。

---

## 2. 架构设计历史

### 2.1 时间线

| 阶段                 | 日期                | 触发事件                     | 产出                                           | 关键变化                                                                                                             |
| ------------------ | ----------------- | ------------------------ | -------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| **P0** 单仓多语言       | 2025-08 → 2026-11 | 一套 API 被移植成 7 种语言，路由开始分叉 | `behavior-spec`、`decisions-v3.md`、v3 查询架构    | 8 亿级流水查询、双级缓存、熔断降级                                                                                               |
| **P1** 安全加固        | 2026-11-16        | 公开仓库暴露明文凭据               | `docs/v3/review/09-public-repo-hardening.md` | 凭据参数化、自托管 runner 收口、`pull_request_target` 清零                                                                     |
| **P2** 全栈升级 + 列存证伪 | 2026-12-09/10     | 组件版本落后，需要重新选型            | `docs/flink/21–23`、pg17-18 全链路               | Flink 2.2.1 / Kafka 4.4 / ES 9.5.7 / Redis 8.2；**列存选型否定**，改行存 + Parquet 冷层                                       |
| **P3** 统一架构 v0.1   | 2026-12-10        | 三仓职责互相渗透，没有历史权威          | `01–05` + 独立审核 + 三方圆桌                        | 圆桌 R3-1～R3-6 → v0.2.2；确立 Bronze 权威、`vehicleRef`、`approvalToken`、ES 门禁                                            |
| **P4** 湖仓基座 spec   | 2026-12-10        | 量级升到 1,000 万/日（峰值 1 亿）   | v1.0 → v1.1，新增文档 10–13                       | **保留期重设 7d→3d / 30d→7d / 13m→90d**；投影源改 Kafka 扇出；模糊检索三级化                                                         |
| **P5** 对抗审核        | 2026-12-11        | 3 名审查员 × 3 轮交叉质询         | v1.2，`reviews/v1.2-adversarial/`             | 65 条变更全部表决落地；DDL 重做；成本决策链修正；工期 40 → 46 周                                                                         |
| **P6** 三支合并        | 2026-12-12        | 三条支线各自演进产生口径冲突           | v1.3                                         | 合并 `iot-flink-deepseek` + `unified-digital-brain-lakehouse-spec` + `unified-lakehouse-v1`；修 21 条缺陷；**容量模型单一事实源** |
| **P7** 目标库校准       | 2026-12-12        | 业务方明确目标库是 openGauss 7    | v1.4，`reviews/v1.4-dialect/`                 | DDL 在 openGauss 7 实跑 → 12 条方言缺陷；**ADR-058 目标库定为 openGauss 7 分布式，PG 18.7 仅回归代理**                                  |

### 2.2 这一路被推翻的 12 个决策（读历史最有价值的部分）

| #  | 原决策                                            | 现决策                                  | 推翻原因                                                                       | 落点                |
| -- | ---------------------------------------------- | ------------------------------------ | -------------------------------------------------------------------------- | ----------------- |
| 1  | openGauss 保留 7 天                               | **3 天**（可配 1–7）                      | 1 亿/日下 7 天 = 7 亿行，索引写放大与备份窗口不可行                                            | ADR-024 / v1.0/11 |
| 2  | ES 保留 90 天                                     | **7 天**（可配 7–30）                     | 90 亿文档 ngram 索引不可承受；ES 降为"热模糊索引"                                           | ADR-025/030       |
| 3  | StarRocks 13 个月全明细                             | **90 天明细 + 13 个月聚合**                 | 明细全留成本翻倍，聚合已够大屏                                                            | v1.0/11           |
| 4  | 投影源 = openGauss CDC                            | **Kafka/Flink 扇出**                   | 14k/s 逻辑解码压力；新鲜度从 10 min 降到 5–10 s                                         | ADR-025/028       |
| 5  | 列存（PG19 / openGauss COLUMN）做在线层                | **行存**，列存只做分析副本                      | 在线负载是点查 + 单行更新 + Outbox 事务；列存不支持部分索引、分区裁剪行为不同                              | ADR-059           |
| 6  | 目标库"GaussDB"泛指，DDL 只在 PG16 验证                  | **openGauss 7.0.0 分布式（3 CN + 3 DN）** | PG16 通过 ≠ openGauss 通过，方言是两套东西                                             | ADR-058           |
| 7  | 分区预建 T-1 ~ T+3                                 | **内联种子 + 尾部追加 + SPLIT 补洞**           | openGauss 不允许补历史分区（`upper boundary MUST overtop last existing`），漏跑一天写入直接失败 | ADR-060           |
| 8  | `mediaId = xxhash64(...)`                      | **128 位 sha256 base32[0:26]**        | 261 亿对象/年，64 位哈希期望碰撞 3 次/年，证据图片会串号                                         | ADR-046           |
| 9  | `ingest_id = xxhash64(topic,partition,offset)` | **`topic:partition:offset` 字符串**     | 90 亿行/年碰撞期望 2.2 次，用于去重会静默丢数                                                | ADR-054           |
| 10 | 三套版本口径并存（设计 3.7+/实测 4.4/采购 3.2+）               | **`14-版本基线与镜像清单.md` 单页收敛**，CI 拦截回退   | 任何一套被单独引用都会出错                                                              | ADR-061           |
| 11 | 成本 264 万 / 359 万（TB 与 TiB 混用）                  | **287 万 / 349 万**（统一 TiB）            | 单位不对齐，小计 ≠ 行和                                                              | ADR-043           |
| 12 | 工期 40 周                                        | **46 周**（+M7 上线后 90 天）               | v1.2 补回滚分级与冷层成本                                                            | 07 §2             |

### 2.3 必须知道的一个坑：两套 v1.0 谱系并存

本分支上**同时存在两份"v1.0"**，口径互相冲突：

| 谱系                    | 位置                                        | 状态                                   |
| --------------------- | ----------------------------------------- | ------------------------------------ |
| `spec` 谱系（2026-12-10） | `docs/unified-platform/spec-legacy/01–10` + 附录 A–H（**已于 2026-12-11 迁入 spec-legacy/**） | **仅接口矩阵、契约、工具链仍有效**；架构/保留期/容量/成本已被取代 |
| 文档集（2026-12-10 起）     | `docs/unified-platform/v1.0/00–15`        | **唯一架构基线**（内容版本 v1.4）                |

冲突举例：`05-ADR与待决事项.md` 写 ES 90 天，`v1.0/00-README.md` 写 ES 7 天。README §1 已声明"冲突时以 `v1.0/` 为准"，每篇 spec 文首也加了谱系声明，但**目录结构没动**——新人仍会先读到旧数字。

> 这是本仓库最大的认知成本。**已于 2026-12-11 修复**：`01–10` 整体迁入 `spec-legacy/`，
> 57 条相对链接重写，C01 链接检查从 183 条扩到 317 条（首轮查出 1 条真断链）。
> 详见 [`T-00-完成报告.md`](./T-00-完成报告.md) 与 ADR-064。

---

## 3. 当前基线一页纸

```
Kafka traffic.raw.v1 (96 分区 / 7d 或 bytes 兜底 72h)
  └─ Flink 扇出 ─┬─ 在线:  openGauss 7 (3d, 行存, 分布式 3CN+3DN) + Redis
                 ├─ 服务:  StarRocks (90d 明细 + 13m 聚合 + 5m 粒度 7d)
                 └─ 湖仓:  OBS → Iceberg Bronze (3y) → Silver → Gold
ES 9.5.7 (7d 热模糊, 可重建)   Trino (冷查询, 非交互)   OBS (图片 90d 滚动 + 证据 3y)
```

| 域           | 权威                                         | 保留   |
| ----------- | ------------------------------------------ | ---- |
| 原始事件历史      | **Bronze**（自 `bronze_start_at` 起，禁止 DB 回填） | 3 年  |
| 在线事务        | openGauss 7                                | 3 天  |
| 指标          | Gold → StarRocks                           | 3 年  |
| 逃费/稽核/收入/预警 | **Backend 本地 MySQL**（`dws_*`，M5-B 单列）      | 不迁湖仓 |

**七条硬约束**：一个数据域一个事实源｜原始事件可追溯｜在线与归档故障隔离｜同步语义按 source/table/key 定义｜车牌/位置/图片是敏感数据｜迁移以兼容对账灰度回滚为先｜数字必须可复算。

**禁止项**：Portal/Backend 直连 openGauss 7、ES、Kafka、Iceberg、Trino、StarRocks、OBS。

---

## 4. 任务现状（按证据分级）

### 4.1 已闭环（有可执行验证）

| 项                               | 证据                                                                       |
| ------------------------------- | ------------------------------------------------------------------------ |
| 设计基线 v1.4                       | `spec_lint.py` → **PASS, errors=0, warnings=2**（两个跨切面指标告警，预期内）           |
| v1.3 的 21 条缺陷（P0×8/P1×9/P2×4）   | `reviews/v1.3-audit/01-缺陷清单.md` 全部"已修复并留证"                               |
| v1.4 的 12 条方言缺陷（P0×4/P1×6/P2×2） | `reviews/v1.4-dialect/01-缺陷清单.md` 全部关闭；DDL 50 条 0 失败、12/12 断言            |
| 契约与工具链                          | 29 个产物无漂移、58 个工具链用例、JCS 与 `rfc8785` 包 19,988 组差分零差异                      |
| Bronze 基座服务                     | 156 用例全绿；本地 e2e 全通过；2 万条吞吐 6,996 条/s；真实 Kafka 3.9.0 + PyIceberg 0.12 已跑通 |
| 452 端点矩阵                        | 452/452 有处置码，空值 0                                                        |
| 容量/成本/保留期                       | `model_check.py --check` 通过；`platform-model.yaml` 单一事实源                  |
| 凭据参数化                           | `09-public-repo-hardening.md`；工作树已无明文，`pull_request_target` 清零           |

### 4.2 代码存在但**未接入主链路**

| 能力        | 现状                                                   | 缺口                                              |
| --------- | ---------------------------------------------------- | ----------------------------------------------- |
| Bronze 归档 | `car-monit-lakehouse`（Python）可跑                      | **生产归档要 5 万条/s，需 Flink 作业**；两者尚未双实现对拍           |
| ES 切换门禁   | `es_cutover.py` 五步门禁完整，有桩 ES 测试                      | 未接到 API `/api/v3/es/activate`，未跑过真实索引           |
| 契约校验      | Python 侧 `validate_events.py` + 服务侧 `fastjsonschema` | **Java / Flink 侧没有同语义实现**，三方会各算一份 `payloadHash` |
| 对账        | `reconcile_bronze.py` 缺口分类完整                         | 未接调度，无真实 Kafka↔Bronze 数据                        |

### 4.3 只有设计、没有代码（**主战场**）

在 `pro-business-api` 里逐项 grep 的实测结果：

| 设计能力                      | 设计落点          | 代码搜索结果                                                                                                                                                                                                       |
| ------------------------- | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Portal Metrics API（18 端点） | ADR-013、04 §5 | `grep -r "portal/metrics"` → **0 命中**                                                                                                                                                                        |
| 身份桥 JWT/JWKS              | ADR-009       | `grep -r "jwks\|JWKS"` → **0 命中**                                                                                                                                                                            |
| 导出审批 `approvalToken`      | ADR-010       | `grep -r "approvalToken"` → **0 命中**                                                                                                                                                                         |
| 调度 `leader_epoch` fencing | ADR-011       | `grep -r "leader_epoch"` → **0 命中**（但 **27 个 `@Scheduled` 实测存在**，与设计描述一致）                                                                                                                                    |
| Iceberg Bronze（Flink 侧）   | ADR-006       | `car-monit-flink` 6 个模块无 archive/iceberg 模块                                                                                                                                                                  |
| StarRocks 写入              | ADR-004       | 仅 DDL 与工具链引用，无 materializer                                                                                                                                                                                  |
| 媒体对象存储 API                | ADR-016       | 无                                                                                                                                                                                                            |
| 用户鉴权                      | ADR-009       | 只有 `InternalEndpointGuardConfig`（`X-Internal-Token`）；**无 `spring-boot-starter-security`**；`pro-base-common` 里有一个**整个文件被注释掉**的 `SecurityInterceptor` + 从未被使用的 `@PermissionAnon`/`@ValidHeader` 注解（死骨架，会误导实现者） |

### 4.4 被外部阻塞（写代码解决不了）

| 阻塞项                              | 影响                     | 现状                            |
| -------------------------------- | ---------------------- | ----------------------------- |
| UUM 全量机构接口                       | 新 API 不可用（fail-closed） | 未签                            |
| GaussDB/openGauss CDC 能力         | 外部表历史接入                | 未探测                           |
| OBS / Catalog / StarRocks 版本 POC | 湖仓上线                   | 未签                            |
| 业务口径（`trailtype`、方向、车牌 key）      | Gold 指标                | 未签                            |
| PII / 保留期                        | 归档长期策略                 | 未签                            |
| RTO / RPO                        | 灾备拓扑                   | 未签（机房级 RTO 4h 已降级为待签，ADR-053） |
| 18 项签字 C-01～C-18                 | 全部容量/成本/合规口径           | 全部"待签"                        |
| 6 个域 Owner                       | 灰度                     | 未指定                           |

### 4.5 未闭环技术项（12 项）

**v1.4 遗留 4 项**：分布式 `DISTRIBUTE BY` 行为（沙箱只有单机）、openGauss ngram 能力、分区表在线 DDL 锁行为、PG 18.7 vs 19.0 吞吐差。

**v1.3 遗留 8 项**：GaussDB 语法行为、20,000/s 持续压测、ES 3 节点 500 QPS、媒体 64 亿行点查 P95、存量图片规模（300–800 TB 估算）、跨 AZ 单价、业务口径、机房级 RTO。

**共性**：全部需要"真实集群 + 真实数据 + 业务签字"，属于 **M0/M2 现场任务**，不是 agent 能关的。

---

## 5. 拆解原则：让 8 个 agent 并行而不撞车

架构文档写得再好，任务拆得不对，多 agent 只会互相覆盖。这里定 5 条硬规则：

1. **写域独占**：每个任务声明独占目录/文件。跨任务共享的文件（根 `pom.xml`、`SecurityConfig`、Flyway 迁移编号段、文档索引）由 **Wave 0 一次性改完**，后续任务只往自己的包里加类。
2. **契约单向**：所有消费方**只读** `contracts/unified-platform/`。改契约唯一通道是「改 `appendix/D-来源注册表.json` → `gen_contracts.py` → 提交」，同一时刻只允许一个 agent 持有契约写锁。
3. **门禁可自证**：每个任务自带一条可执行验收命令，agent 不需要读别人的代码就能判断自己完成没有。
4. **Mock 先行**：有上游依赖的任务（如 Portal Metrics 依赖 Gold），先用 fixture 把接口固定下来，不等上游。
5. **不做"顺手重构"**：任务边界外的文件一律不改。发现别处有问题，写进 `docs/unified-platform/reviews/` 的待办，不要改。

---

## 6. Todo List（按优先级排序）

优先级定义：**P0 = 阻断其他任务或阻断上线**；**P1 = 主链路，决定能不能交付**；**P2 = 验收与治理，依赖 P1 产出**。


### P0 — 地基与阻断项（Wave 0 串行 3 天 → Wave 1 六路并行）

| ID       | 任务                                          | 写域（独占）                                                                                              | 依赖   | 交付物                                                                         | 验收命令                                                                                                                                             | 人日 |
| -------- | ------------------------------------------- | --------------------------------------------------------------------------------------------------- | ---- | --------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | -- |
| **T-00** ✅ | **工程骨架与写域划分**                               | 根 `pom.xml`、`car-monit-flink/pom.xml`、2 个 Maven 模块、9 个写域包、`NUMBERING.md`、`.github/CODEOWNERS` | —    | 2 模块 + 9 包 + 写域表 + CODEOWNERS（**已完成，见 T-00 完成报告**）                                           | `mvn -DskipTests clean package` SUCCESS；`gen_migrations.py --check` OK；`spec_lint` PASS                                                                                 | 2  |
| **T-00b** | **Boot 4.1.2 / JDK 21 移植**（不 merge 分支，参考 `prototype/jdk21-port`） | 根 `pom.xml`、`pro-base-common/**`、`pro-business-api/**`（升级相关）、`docker/java.Dockerfile`、4 个 CI workflow、`deploy/standalone/**`、ADR、`docs/flink/{00,02,06}` | T-00 | Boot 4.1.2 + JDK 21 + jakarta + Jackson 3；**删除 `VehicleTrackFlinkJob` 骨架及 5 个 Flink 依赖**；ADR-062 重写为 major=65；**1 个上下文冒烟测试** | `mvn -DskipTests clean package` SUCCESS；25+115+156 测试全绿；`spec_lint` PASS；硬编码 IP 0 命中；`spring.redis` 前缀 0 命中；`VehicleTrackFlinkJob` 0 引用；**冒烟能红能绿** | 5 |
| **T-01** | **Java 契约运行时（JCS + 校验）**                    | `unified-contract/`（T-00 已建骨架）                                                                            | T-00 | RFC 8785 实现、envelope 校验器、`eventId`/`sourceKey` 推导                           | 与 `tools/unified-platform/jcs.py` 对拍 20 个 RFC 向量 + 1 万随机双精度**零差异**；`mvn -pl unified-contract test` 绿                                             | 5  |
| **T-02** | **身份桥：BFF RS256 JWT + JWKS + org scope 求交** | `pro-business-api/.../auth/**`、`config/SecurityConfig*`                                             | **T-00b** | BFF 签发、API 验签、`jti` denylist、scope 求交、fail-closed                           | **MVE-7 八类越权全过**：无 token 401／过期 401／`orgScopes=[]` 403／越界 orgCode 403／UUM down 503（即使缓存未过期）／共享 token 不得当用户 token／`/base/**` 受保护／`/portal/**` 受保护 | 8  |
| **T-03** | **导出审批：approvalToken + introspection**      | `.../v3/export/**`、`.../export/approval/**`                                                         | T-02 | RS256 签发、claims 校验、`POST /api/backend/v1/approvals/{id}/verify`（mTLS）、任务状态机 | **MVE-3**：共享 token 403／无 approval 403／有效 200／introspection 不可用 503 且**不放行**／`exp>600s` 拒绝                                                        | 5  |
| **T-04** | **调度选主：`leader_epoch` fencing + 27 任务纳管**   | `.../scheduler/**`（**无需迁移**：`ctl.leader_epoch` 已在基线）                                        | T-00 | 三部署单元拆分、advisory lock、30s 租约/10s 续租、写入端 `epoch` 校验                         | **MVE-5**：2 副本 24h／`kill -9` leader ≤60s 接管／旧 leader **0 写**／无重复物化／27 个 `@Scheduled` 全部有归属                                                       | 6  |
| **T-05** | **Flink Bronze 归档作业**                       | `car-monit-flink/flink-trail-archive/**`（新模块）                                                       | T-01 | Kafka → 契约校验 → PII(HMAC/AES) → Iceberg Bronze；位点绑快照                         | **MVE-1** 行数规则（append-only/每次投递一行/`ingest_id` 物理键）；与 `car-monit-lakehouse` **同表同位点语义对拍**；2 万条/s 无 DLQ                                            | 10 |
| **T-06** | **凭据轮换 + Secret Scan 门禁**                   | `.github/workflows/secret-scan.yml`、`docs/security/**`                                              | —    | gitleaks 类扫描、历史清理记录、轮换 checklist                                            | 注入一条假 token 到测试分支 → CI **必须红**；全仓 `git log -p` 无明文凭据                                                                                             | 2  |

> **T-00 为什么必须串行**：6 个后续任务都要改 `pom.xml`、都要申请 Flyway 版本号、都要在 `SecurityConfig` 注册自己的路径。这三个文件是并行开发的唯一天然冲突点。

### P1 — 主链路（Wave 2 六路并行 → Wave 3 串接；T-10 无前置，可提前到 Wave 1）

| ID       | 任务                                     | 写域                                                           | 依赖        | 交付物                                                      | 验收                                                                                                                                                | 人日 |
| -------- | -------------------------------------- | ------------------------------------------------------------ | --------- | -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- | -- |
| **T-07** | **Portal Metrics API（18 端点）**          | `.../portal/**`                                              | T-02      | 18 个端点 + 6 个响应头 + L0–L5 降级阶梯                             | 与 `appendix/F-portal-metrics-openapi.yaml` 逐端点一致；**旧 `/bigscreen/stats/*` body 字节级不变**（golden 对比）；任何降级响应必带 `asOf/source/degraded`；**不得把失败伪装成空结果** | 10 |
| **T-08** | **ES 五步门禁接入**                          | `.../service/v3/es/cutover/**`（既有 5 个类不动）                                               | T-02      | 别名切换端点 + readiness 报告校验 + 回滚状态文件（**不是**既有 `/api/v3/es/activate`，那是引擎切换）              | **MVE-6**：报告不合格拒绝切换且**不改别名**；切换必须**单次 `POST /_aliases`**（无检索真空）；`REBUILD` 域 `stale_docs=0`                                                        | 5  |
| **T-09** | **Silver 8 类标准化 + DQ**                 | `car-monit-lakehouse/src/lakehouse/silver/**`                | T-05      | 8 类 DWD、SCD2 维度、DQ 规则、lineage                            | 对账差异 **< 0.01%**；`sourceVersion` 收敛正确；DELETE 生成 tombstone；迟到/乱序/跨日样本全过                                                                            | 15 |
| **T-10** | **媒体对象存储 + 媒体 API**                    | `.../media/**`、`lakehouse/media/**`                          | T-00      | 内容寻址 `img_+base32(sha256)[0:26]`、缩略图、签名 URL、生命周期、删除审计    | **MVE-9**：40 天模拟分层正确，费用偏差 <15%；同内容同键幂等；TTL 300/600/3600s；删除有审计                                                                                    | 12 |
| **T-11** | **Backend 去写化 / `dws-worker` 拆分**      | `.../dws/**`（迁出）、backend 仓                                   | T-04      | 冻结→迁读→迁写→退役四步；`DwsEtlService` 迁出 API                     | **M5-B 五项**：API 无 MySQL 连接；`dws-worker` 独立部署；`X-Data-Source=BACKEND_LEGACY_DB` 有标识；单写入者 SQL 证明                                                    | 10 |
| **T-12** | **三方契约一致性门禁**                          | `tools/unified-platform/tests/`、`unified-contract/src/test/` | T-01、T-05 | Java / Python / Flink 三实现 `payloadHash` 与校验结果对拍          | 同一批 golden + 负向样本，三方**判定与错误码逐例一致**，否则 CI 红                                                                                                        | 3  |
| **T-13** | **Gold 9 主题 + StarRocks materializer** | `lakehouse/gold/**`、`deploy/sql/.../starrocks/`              | T-09      | 9 个 Gold 主题、35 指标、单写入者 materializer                      | 重算幂等；leader+fencing 单写；双跑差异达 `appendix/C` 阈值（金额 0 分差、Top-N ≥99%）                                                                                  | 12 |
| **T-14** | **指标双跑 + fixture**                     | `tools/unified-platform/tests/fixtures/metrics/`             | T-13      | 每 `metricId` 3 组 fixture + 双跑报告                          | `metric_diff.py` 对**故意改坏**的 fixture 必须报差异；`blocked`/`none`/`sla` 单独记账不静默                                                                          | 4  |
| **T-15** | **三路对账体系**                             | `lakehouse/reconcile/**`、调度注册                                | T-05、T-09 | Kafka↔Bronze（offset 全覆盖）、Bronze↔Silver、Silver↔Gold       | **未知差异 = 验收失败**；`pre_bronze_gap` 按 topic/partition 登记并待签；`RETENTION_EXPIRED` 单独列出                                                                 | 5  |
| **T-16** | **Portal 双读 Adapter（收费域首个）**           | `.../portal/adapter/toll/**`                                 | T-07、T-13 | 5 个 Controller 的 Adapter + 开关 `portal.adapter.toll.mode` | shadow 7 天 0 未解释差异；开关 off 能回旧读；金额 0 分差                                                                                                            | 8  |
| **T-17** | **Trino 冷查询 / >90 天异步检索**              | `.../large/**`、`lakehouse/trino/**`                          | T-09      | 异步任务 + 结果落 OBS + 签名 URL                                  | 按窗口分档 SLO；**不回退 openGauss `LIKE`**；任务可续跑                                                                                                          | 6  |
| **T-18** | **452 矩阵处置码业务复核**                      | `appendix/A-*.csv`（只改处置码与 owner）                             | —         | 452 行 Owner 与理由补全                                        | 空值 0（已达成）；**112 个 KEEP 有 owner + 理由**；`DEPRECATE` 有下线日期                                                                                           | 3  |

### P2 — 验收与治理（Wave 4，依赖 P1 产出）

| ID       | 任务                                     | 依赖             | 验收                                                                                | 人日 |
| -------- | -------------------------------------- | -------------- | --------------------------------------------------------------------------------- | -- |
| **T-19** | 容量压测 T1–T12（含 5,000/s 突发、1 亿/日 × 30 天） | T-05、T-09、T-13 | T1–T12 全达标；不达标出扩容触发线与降级方案                                                         | 10 |
| **T-20** | 灾备演练 RTO/RPO                           | T-07、T-13      | 在线 RTO 5min/RPO 0；湖仓 RTO 2h/RPO 15min；演练报告                                        | 5  |
| **T-21** | 灰度 Runbook + 6 域开关                     | T-16           | 每域一张 Runbook（开关/阈值/回滚/退出）；回滚演练通过                                                  | 4  |
| **T-22** | 图片生命周期 40 天模拟                          | T-10           | 分层正确、费用偏差 <15%                                                                    | 4  |
| **T-23** | 文档收敛（谱系清理 + 计数修正）                      | 全部             | 顶层 `01–10` 移入 `spec-legacy/` 或加醒目横幅；`v1.2 台账 65 条` vs 文档头 `68 条` 口径统一；ADR-062+ 登记 | 3  |
| **T-24** | Go-Live 清单 + 变更单                       | T-19…T-23      | README §6 的 11 个 checkbox 全绿；三方签字                                                 | 2  |

**工作量合计 164 人日**（P0 43 / P1 93 / P2 28，不含外部签字等待）。

---

## 7. 并行编排

### 7.1 依赖图

```mermaid
flowchart TD
  T00[T-00 骨架/写域] --> T01[T-01 Java 契约]
  T00 --> T02[T-02 身份桥]
  T00 --> T04[T-04 调度选主]
  T00 --> T10[T-10 媒体]
  T01 --> T05[T-05 Flink Bronze]
  T01 --> T12[T-12 三方对拍]
  T02 --> T03[T-03 导出审批]
  T02 --> T07[T-07 Portal Metrics]
  T02 --> T08[T-08 ES 门禁]
  T04 --> T11[T-11 Backend 去写化]
  T05 --> T09[T-09 Silver]
  T05 --> T15[T-15 对账]
  T09 --> T13[T-13 Gold]
  T09 --> T17[T-17 Trino]
  T13 --> T14[T-14 双跑]
  T13 --> T16[T-16 收费域 Adapter]
  T07 --> T16
  T16 --> T21[T-21 灰度]
  T19[T-19 压测] --> T24[T-24 Go-Live]
```

> 未画出的 **T-06（Secret Scan）/ T-18（矩阵复核）/ T-22（生命周期模拟）/ T-23（文档收敛）** 无前置依赖，可随时插入任意空档。

### 7.2 八路 agent 编组（Wave 1 + Wave 2 重叠期）

| Agent     | 独占写域                                   | 任务序列                      | 不与谁撞                        |
| --------- | -------------------------------------- | ------------------------- | --------------------------- |
| **A-契约**  | `unified-contract/`                    | T-01 → T-12               | 只碰新模块，不碰 API                |
| **A-身份**  | `.../auth/`、`config/SecurityConfig*`   | T-02 → T-03               | 与 A-调度 无关（T-00 已拆好包）        |
| **A-调度**  | `.../scheduler/`                       | T-04 → T-11               | 与 A-身份 无关                   |
| **A-流**   | `car-monit-flink/flink-trail-archive/` | T-05 → T-09               | 与 A-湖仓 分属两仓                 |
| **A-湖仓**  | `car-monit-lakehouse/`                 | T-10 → T-15 → T-13        | 与 A-流 靠契约对拍解耦               |
| **A-API** | `.../portal/`、`.../v3/es/`             | T-07 → T-08 → T-16        | 与 A-身份 靠 T-02 产出的 filter 解耦 |
| **A-数据**  | `deploy/sql/`、`tools/`                 | T-14 → T-18 → T-23        | 只改 SQL 与工具                  |
| **A-验收**  | `docs/reviews/`、`tests/perf/`          | T-19 → T-20 → T-21 → T-24 | 只写报告与压测脚本                   |

### 7.3 关键路径

`T-00 → T-01 → T-05 → T-09 → T-13 → T-16 → T-21 → T-24` ≈ **58 人日**，是压缩总工期的唯一杠杆。  
`T-00b → T-02 → T-07 → T-16` 是第二条独立长链（**23 人日**，原 18 + T-00b 5），可与湖仓线并行；
它不在关键路径上，但 T-00b 是它的硬前置——**T-00b 拖一天，T-02 就晚一天开工**。

> T-00b 之所以插在 T-01 旁边而不是后面：两者写域不重叠（T-01 只写 `unified-contract/**`），
> 且 T-00b 是唯一会改根 `pom.xml` 与 `application.yml` 的任务，必须赶在 T-02/T-07/T-08 开波次之前改完。

---

## 8. 风险与反模式

| # | 风险                                | 后果                        | 处置                                               |
| - | --------------------------------- | ------------------------- | ------------------------------------------------ |
| 1 | **多个 agent 同时改 `pom.xml` / 迁移编号** | 合并冲突、CI 红                 | T-00 一次性预留；之后任何任务不得改根 pom                        |
| 2 | **各写一份 `payloadHash`**            | 哈希不一致，对账永远失败              | T-01 先固化 + T-12 强制对拍，禁止在业务代码里就地实现                |
| 3 | **拿 PG 结论当 openGauss 结论**         | v1.3 的 21 条修复就是这么来的（D-33） | 所有 DDL 结论必须由 `ddl_harness.py` 打印引擎版本；低于基线直接退出码 2 |
| 4 | **"文档改过了"当成"验证过了"**               | 21 条缺陷里 3 条是"文档闭环、系统不闭环"  | 每个任务必须有**能失败**的验收命令；只测通过等于没测                     |
| 5 | **等签字**                           | 18 项签字 + 6 项外部依赖，全等就停摆    | 全部按默认决策推进（fail-closed / 默认值），签字只影响上线门禁，不影响开发     |
| 6 | **顺手重构**                          | 8 个 agent 互相覆盖            | 任务边界外一律不改，问题写进待办                                 |

---

## 9. 你现在该做的三件事

1. **今天**：跑 `T-00`，把写域和骨架定下来。这一步不做，后面开 8 个 agent 就是灾难。
2. **本周**：`T-01 + T-02` 两条线并起。它们决定后面 20 个任务的接口形态。
3. **同时**：把 18 项签字拆成"必须签才能上线"（C-01/02/03/11/13/14）和"可以先按默认值跑"（其余 12 项），别让签字阻塞开发。

---

## 附录：本次分析的复现命令

```bash
git clone --single-branch --branch docs/unified-lakehouse-v1 \
  https://github.com/kai-cn/car-monit-api.git repo
cd repo && git log --oneline -1          # 9cb26776
python3 tools/unified-platform/spec_lint.py            # PASS, errors=0
grep -rn "@Scheduled" --include=*.java pro-business-api | wc -l    # 27
grep -rl "portal/metrics" --include=*.java .            # 0 命中
grep -rl "jwks\|approvalToken\|leader_epoch" --include=*.java .    # 0 命中
```

配套文件：

- `tasks/backlog.csv` — 可直接导入 GitHub Issues / Jira 的结构化清单
- `tasks/agent-briefs.md` — 8 份可直接投喂给 agent 的任务卡
