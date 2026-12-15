# ADR 索引（自动生成，勿手改）

> 由 `tools/unified-platform/adr_index.py --write` 生成；
> 门禁 `--check` 会验证：引用必有定义、定义不重复、本文件与生成结果一致。
> 改 ADR 之后请重跑 `--write`，否则 CI 红。

共 **71** 条，分布在 6 个文件。

| 编号 | 主题 | 状态 | 出处 | 另见 |
|---|---|---|---|---|
| ADR-001 | 系统职责边界 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:62 | — |
| ADR-002 | 权威模型：热窗口 OLTP + 湖仓历史权威 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:81 | — |
| ADR-003 | 表格式：Iceberg v2，不引入 Paimon | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:101 | — |
| ADR-004 | 在线分析服务层：StarRocks | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:122 | — |
| ADR-005 | 检索分层：ES 仅 90 天 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:139 | — |
| ADR-006 | 归档权威：Bronze + 禁止 DB 回填 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:158 | — |
| ADR-007 | 车牌双键 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:175 | — |
| ADR-008 | 修订与删除 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:193 | — |
| ADR-009 | 身份桥与 fail-closed | 采纳（条件） | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:208 | — |
| ADR-010 | 导出审批 | 采纳（条件） | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:229 | — |
| ADR-011 | 调度选主 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:243 | — |
| ADR-012 | 实现权威与多语言 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:258 | — |
| ADR-013 | 门户契约冻结 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:273 | — |
| ADR-014 | Gold 与 dws_* 边界 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:285 | — |
| ADR-015 | Kafka 分层存储 | 采纳（条件） | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:298 | — |
| ADR-016 | 图片对象存储 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:311 | — |
| ADR-017 | 轨迹身份 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:323 | `docs/unified-platform/v1.0/01-概要设计.md`:286 |
| ADR-018 | 一致性与对账 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:333 | `docs/unified-platform/v1.0/01-概要设计.md`:287 |
| ADR-019 | 多租户与数据范围 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:344 | `docs/unified-platform/v1.0/01-概要设计.md`:288 |
| ADR-020 | 降级阶梯 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:354 | `docs/unified-platform/v1.0/01-概要设计.md`:289 |
| ADR-021 | 数据保留 | 采纳（条件） | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:360 | `docs/unified-platform/v1.0/01-概要设计.md`:290 |
| ADR-022 | 时间与坐标 | 采纳 | `docs/unified-platform/spec-legacy/05-ADR与待决事项.md`:378 | `docs/unified-platform/v1.0/01-概要设计.md`:291 |
| ADR-023 | 图片保留 90 天滚动，重点 1 年、证据 3 年 WORM | 待业务签字 | `docs/unified-platform/v1.0/01-概要设计.md`:292 | — |
| ADR-024 | 服务层采用"明细 90 天 + 聚合 13 个月"双层保留 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:186 | — |
| ADR-025 | ES 收缩为 7 天热模糊索引，投影源改为 Kafka | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:202 | — |
| ADR-026 | openGauss 7 在线保留 3 天，重放由 Kafka + OBS Raw 承担 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:222 | — |
| ADR-027 | 湖格式维持 Iceberg V2，不引入 Paimon | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:244 | — |
| ADR-028 | 服务层直写与资产层入湖拆为两个消费者 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:256 | — |
| ADR-029 | 图片增加缩略图与角色维度，列表只读缩略图 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:275 | — |
| ADR-030 | 模糊检索三级路由，禁止回退 openGauss 7 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:291 | — |
| ADR-031 | Kafka 本地 7 天 + OBS Raw 长重放，不依赖开源 tiered storage | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:308 | — |
| ADR-032 | 稽核作为一等场景，独立 Gold 模型与证据链 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:319 | — |
| ADR-033 | 多 AZ 部署与分级容灾 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:330 | — |
| ADR-034 | 查询配额与成本归集 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:347 | — |
| ADR-035 | 版本基线冻结 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:357 | — |
| ADR-036 | 车牌明文访问与动态脱敏 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:373 | — |
| ADR-037 | 不引入第二套 MPP | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:383 | — |
| ADR-038 | 大屏指标走 Gold + MV + Redis，Trino 不进同步路径 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:393 | — |
| ADR-039 | 湖仓独立部署域，不与在线混部 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:399 | — |
| ADR-040 | Schema Registry 与兼容性策略 | — | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:405 | — |
| ADR-041 | 保留期为单一事实源：lake.retention.config（Git 托管）渲染 DDL 动态分区、视图谓词、02 路由树、08 成本模型、09 指标窗口五处引用；doc-lint 扫描硬… | 采纳（Round3 3/3） | `docs/unified-platform/v1.0/11-架构复核与决策记录.md`:417 | — |
| ADR-042 | 保留期与容量输入收敛为单一 YAML，文档与 DDL 由它渲染 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:10 | — |
| ADR-043 | 容量与成本的单位、口径、唯一出处 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:24 | — |
| ADR-044 | 媒体元数据在线 90 天、日分区，历史随图片入湖 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:38 | — |
| ADR-045 | 审计哈希链采用"链头表 + 单写者"协议 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:52 | — |
| ADR-046 | mediaId 改 128 位，禁止 64 位哈希做业务主键 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:66 | — |
| ADR-047 | 8–90 天车牌检索：只承诺"后 4 位 + 前缀"，不承诺任意包含式 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:80 | — |
| ADR-048 | 冷热联合视图必须"全类目 + 双侧时间界" | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:95 | — |
| ADR-049 | Kafka 双阈值保留：7 天是承诺，retention.bytes 是保险丝 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:109 | — |
| ADR-050 | 图片对象按季度分桶，年度桶规则作废 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:123 | — |
| ADR-051 | OBS 对账：日增量前缀清单 + 月全量 + 抽样校验 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:137 | — |
| ADR-052 | ES 不做快照，RTO 4h / RPO 0，靠 Kafka + OBS Raw 重建 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:151 | — |
| ADR-053 | 机房级灾备不在本期 BOM，RTO 从 4h 改为 24h | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:165 | — |
| ADR-054 | ingest_id 改用 topic:partition:offset 字符串 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:179 | — |
| ADR-055 | 抓拍→图片比率固定为 3.0（常态）/ 1.0（峰值） | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:193 | — |
| ADR-056 | 存量图片迁移速率 5–9 TiB/日，周期 3–6 个月 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:207 | — |
| ADR-057 | 三分支合并后的单一基线规则 | — | `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md`:221 | — |
| ADR-058 | 在线库目标定为 openGauss 7.0.0（分布式），PostgreSQL 18.7 仅作回归代理 | — | `docs/unified-platform/reviews/v1.4-dialect/02-决策记录.md`:7 | — |
| ADR-059 | 在线热层继续用行存，openGauss 列存只做分析副本 | — | `docs/unified-platform/reviews/v1.4-dialect/02-决策记录.md`:37 | — |
| ADR-060 | 分区策略：内联种子 + 尾部追加 + SPLIT 补洞，不设 DEFAULT 分区 | — | `docs/unified-platform/reviews/v1.4-dialect/02-决策记录.md`:60 | — |
| ADR-061 | 版本口径单页化，CI 拦截回退 | — | `docs/unified-platform/reviews/v1.4-dialect/02-决策记录.md`:82 | — |
| ADR-062 | 契约运行时跨两个 reactor 复用：Java 21 字节码 + 零依赖 + 根 reactor 模块 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:12 | — |
| ADR-063 | 迁移编号由生成器独占，禁止手写 SQL 文件 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:56 | — |
| ADR-064 | 两套 v1.0 谱系在目录上分开，基线文档纳入门禁 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:88 | — |
| ADR-065 | 收费站归属：出口站优先、缺则入口站，facility_id 与之对齐 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:129 | — |
| ADR-066 | 轨迹主键 trajectory_id 取来源 trajectoryId，cid 降级为兼容列 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:164 | — |
| ADR-067 | 处置时长起点取"发现时间"，负值不取绝对值，分母与分子配对 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:191 | — |
| ADR-068 | 服务区营收独立成表，无生产者时登记为 pending 而非填 0 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:219 | — |
| ADR-069 | 设备日可用性为派生表，心跳超时 10 分钟，应在线分钟默认全天 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:251 | — |
| ADR-070 | 缩略图契约改为 200 + MediaUrl（改契约，不改实现） | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:284 | — |
| ADR-071 | 物理主键与业务幂等键分离：event_seq 雪花 ID 作主键，event_id 保留为业务键 | — | `docs/unified-platform/v1.0/15-工程决策记录.md`:316 | — |

## 按文件分布

| 文件 | 条数 | 编号范围 |
|---|---|---|
| `docs/unified-platform/reviews/v1.3-audit/02-决策记录.md` | 16 | ADR-042–ADR-057 |
| `docs/unified-platform/reviews/v1.4-dialect/02-决策记录.md` | 4 | ADR-058–ADR-061 |
| `docs/unified-platform/spec-legacy/05-ADR与待决事项.md` | 22 | ADR-001–ADR-022 |
| `docs/unified-platform/v1.0/01-概要设计.md` | 1 | ADR-023–ADR-023 |
| `docs/unified-platform/v1.0/11-架构复核与决策记录.md` | 18 | ADR-024–ADR-041 |
| `docs/unified-platform/v1.0/15-工程决策记录.md` | 10 | ADR-062–ADR-071 |
