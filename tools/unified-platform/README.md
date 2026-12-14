# 统一平台工程化工具链

把 `docs/unified-platform` 里的**约定**变成**可执行门禁**。文档说"452 个端点必须
100% 有处置码"，这里就有脚本在 CI 里拦住第 453 个没处置的端点；文档说"payloadHash
用 RFC 8785"，这里就有跨语言一致的实现和测试向量。

设计原则只有一条：**检查必须能失败**。只测"通过"的门禁等于没有门禁，所以
`tests/test_toolchain.py` 里有一半用例是故意改坏文档、改坏矩阵、删掉建表语句，
断言门禁确实报错。

## 工具清单

| 工具 | 解决的问题 | 对应文档 | 无签署依赖 |
|---|---|---|---|
| `spec_lint.py` | 文档/附录一致性（C01–C12） | 01–10、附录 A–H | 是 |
| `jcs.py` | `payloadHash` 的 RFC 8785 规范化 | 02 §2.1 | 是 |
| `gen_contracts.py` | 从来源注册表生成 JSON Schema + golden 样本 | 02 §2/§3、附录 D | 是 |
| `validate_events.py` | 事件结构与业务规则校验（S/E/V/T/H/P） | 02 §2–§4、§13 | 是 |
| `metric_diff.py` | 指标双跑比对（4 类阈值） | 02 §10.2、附录 C | 是（口径签字前可先跑） |
| `reconcile_bronze.py` | Bronze offset 对账、缺口分类 | 02 §12、附录 E | 是（缺口签字前可先算） |
| `gen_migrations.py` | 附录 E → 可执行迁移集（ctl/lake 分流） | 附录 E、04 §10.1 | 是 |
| `es_cutover.py` | ES 五步门禁：就绪校验 + 原子别名切换 + 回滚 | 08 P1-11、04 §10.2 | 是（切流决策仍需人签字） |
| `version_check.py` | 版本基线单一事实源（V01–V03）：文档版本头与产物一致 | README §1、附录 A | 是 |
| `model_check.py` | 容量/成本/保留期模型可复算（YAML 为唯一事实源） | 06 容量模型 | 是 |
| `runbook_check.py` | 六域 × 四要素灰度 Runbook 完整 | 16 灰度 Runbook | 是（切流仍需签字） |
| `matrix_review.py` | 452 矩阵处置码复核（M01–M05） | 11 矩阵 | 是（处置码需业务签字） |
| `dr_check.py` | 灾备 RTO/RPO 预算逐环节可加总 | v1.6-dr 方案 | 是（实测值待演练） |
| `golive_check.py` | Go-Live 11 项清单：证据文件存在 + 责任人 + 签字位 | 17 Go-Live 清单 | 是（签字本身需人） |
| `workflow_check.py` | 门禁自身的自洽：`gate.needs` 覆盖引用、脚本存在、`if: always()`、工具清单同步 | 本文件 | 是 |
| `image_pins.py` | 镜像固化：compose/CI 里的镜像 tag 必须等于 `deploy/images.env`；未登记镜像与无原因豁免都红 | `v1.0/14-版本基线与镜像清单.md` §2.1 | 是 |
| `ddl_harness.py` | DDL 在真实引擎（openGauss 7 / PG 18）上跑 | 附录 E | 是（需容器） |
| `portal_parity.py` | Portal 指标双读影子比对（0 分容差） | 05 Portal | 是（现网 SQL 待提供） |
| `negative_cases.py` | 16 条负向样本的唯一来源（Python/Java/Flink 三方共用） | 02 §13 | 是 |
| `doc_consistency.py` | 台账条数与 README 声明一致；版本头可解析；ADR 索引无断链 | backlog.csv、`ADR索引.md` | 是 |
| `adr_index.py` | 生成/校验 ADR 索引：引用必有定义、定义不重复、索引不过期 | `docs/unified-platform/ADR索引.md` | 是 |
| `write_domain.py` | 写域审计：`jl_data01.dws_*` 只允许一个写点，且 `@LeaderOnly` + `isLeader` 守卫必须在 | `18-T11去写化冻结清单.md` | 是 |
| `check_no_mysql.py` | API 去 MySQL 审计：`pro-business-api` 源码/配置/pom 里不得再出现 MySQL 驱动、JDBC URL 或手搓数据源 | `18-T11去写化冻结清单.md` §M5-B | 是 |

需要外部输入的（UUM 契约、GaussDB 解码能力、OBS/Catalog POC、业务口径签字、
PII/保留签字、RTO/RPO）**不在本目录**——那些等签字，不是写代码能解决的。

## 快速开始

```bash
# 一次性全跑（CI 等价）
python3 tools/unified-platform/spec_lint.py
python3 tools/unified-platform/jcs.py --selftest
python3 tools/unified-platform/gen_contracts.py --check
python3 tools/unified-platform/validate_events.py --selftest
python3 tools/unified-platform/gen_migrations.py --check
python3 tools/unified-platform/tests/test_toolchain.py
```

依赖：Python 3.11+；`pyyaml`（OpenAPI 结构校验）、`jsonschema`（事件 Schema 校验）
可选，缺了会降级为最小校验并给出提示，不会静默跳过。

## spec_lint.py

```
python3 tools/unified-platform/spec_lint.py          # 人类可读
python3 tools/unified-platform/spec_lint.py --json   # CI 消费
python3 tools/unified-platform/spec_lint.py -q       # 只看失败项
```

| 检查 | 内容 | 失败意味着 |
|---|---|---|
| C01 | 相对链接存在（含锚点前的路径） | 文档断链 |
| C02 | 版本头 `v1.0` / 日期统一 | 有人改了正文没改版本 |
| C03 | ADR 索引表与详情标题一一对应且 001–022 连续 | 加了 ADR 没登记，或编号跳号 |
| C04 | OPEN 001–020 连续，且每项有默认决策与关闭证据 | 待决事项退化成"待确认" |
| C05 | 矩阵 452 行、16 列全非空、处置码/风险级合法、迁移项有目标与契约测试 | 接口清单被改坏 |
| C06 | 附录交叉引用：来源数、指标端点存在于 OpenAPI、字段映射 golden、Provider、保留矩阵 | 附录之间对不上 |
| C07 | README 声称的规模数字与实际产物行数一致 | 文档吹的数字和产物不符 |
| C08 | Mermaid 结构配对（flowchart 的 subgraph/end、sequence 的 alt/par/end） | 图画崩了 |
| C09 | JSON/YAML 可解析、CSV 列数一致且有 BOM | 机读产物坏掉 |
| C10 | DDL 建表数 = 11、括号平衡、每表有主键或 Iceberg 属性 | DDL 被误改 |
| C11 | 指标「阈值规则」齐全可解析，且与人类「阈值」语义一致 | 两列各说各话，双跑阈值失真 |
| C12 | 迁移集表集合 = 附录 E，且 `ctl/` 不出现 `lake.*` | 只部署了一半的表 |

## jcs.py

`payloadHash` 必须跨语言一致（Java Flink / Python 工具 / Go 服务算同一个值）。
`json.dumps(sort_keys=True)` 与 RFC 8785 在数字格式和字符串转义上不等价，所以
自带实现：

- 键按 **UTF-16 code unit** 排序（不是码点）
- 数字按 ECMAScript `Number::toString`（最短往返 + ES 指数阈值）
- 拒绝 NaN/Infinity、非字符串键、孤立代理对

验证强度：RFC 8785 附录 B 的 20 个 IEEE-754 向量全过；与官方 `rfc8785` 包做
差分测试，**19,988 个随机双精度 + 3,000 个随机嵌套结构零差异**。

```bash
python3 tools/unified-platform/jcs.py --selftest
echo '{"b":1,"a":2}' | python3 tools/unified-platform/jcs.py
```

## gen_contracts.py

唯一事实源是 `appendix/D-来源注册表.json`。产物在 `contracts/unified-platform/`：

- `json-schema/raw-envelope.v1.schema.json`（02 §2 信封）
- `json-schema/standard-event.v1.schema.json`（02 §3 标准事件）
- `json-schema/source/<系统>.<事件>.schema.json`（12 个来源，**自包含**，无外部 `$ref`）
- `examples/<系统>.<事件>.json`（12 个 golden 最小样本）

```bash
python3 tools/unified-platform/gen_contracts.py          # 生成
python3 tools/unified-platform/gen_contracts.py --check  # CI 漂移检测
```

样本只填注册表声明过的字段（主键/业务时间/车牌/方向），**不编造业务字段**——
否则下游会把样例当完整契约。

## validate_events.py

```bash
python3 tools/unified-platform/validate_events.py --selftest
python3 tools/unified-platform/validate_events.py events.ndjson
cat events.ndjson | python3 tools/unified-platform/validate_events.py -
```

规则分组：`S` 结构、`E` 信封、`V` 版本、`T` 时间、`H` 哈希、`P` 车牌。几条关键的：

- `E002/E003`：`eventId` 前缀与事件类型必须和 `sourceSystem/sourceEventType` 一致（`IOTDA` 作为 `HUAWEI_IOTDA` 别名）
- `E005/E006`：`payload` 必须含主键列，且 `sourceKey` 等于主键列推导值（多列按 `k1=v1|k2=v2` 字典序）。
  **`DELETE` 不参与推导**——业务键只在信封 `sourceKey` 上，`payload` 必须为空对象（`E008`），
  再拿空 `payload` 推主键只会把合法删除判成缺列
- `E007`：`operation` 必须在该来源注册的能力内（如 `GantryCapture` 不支持 `DELETE`）
- `V001/V002`：无版本必须 `SOURCE_VERSION_UNKNOWN`，有版本必须 `ORDERED`
- `T006`：`businessDate` 必须等于 `eventTime` 在来源时区下的日期
- `H002`：`payloadHash` 重算不一致即失败（`--lenient-hash` 可降级为告警，仅供排查历史数据）

## metric_diff.py

```bash
python3 tools/unified-platform/metric_diff.py --selftest
python3 tools/unified-platform/metric_diff.py \
    --old legacy.csv --new v1.csv --out report.md
```

输入 CSV 固定列：`metricId,scope,windowStart,windowEnd,value`；集合类指标 `value`
用 `|` 分隔。

阈值读注册表「阈值规则」列：`exact` / `abs:x` / `pp:x` / `rel:x` / `topn:x` /
`blocked` / `none` / `sla:<节>`。**规则无法解析直接失败**，不猜宽容值。

三条不妥协的语义：

1. 缺失键按差异计，不按 0 补齐——补齐会把"新实现漏算"伪装成"数值一致"
2. `blocked`/`none`/`sla` 不参与数值比对，但在报告里单独记账，不会静默消失
3. 未登记指标判 `UNKNOWN_METRIC`，不放过

## reconcile_bronze.py

```bash
python3 tools/unified-platform/reconcile_bronze.py --emit-sql > gaps.sql
# 在 Trino 上跑 gaps.sql 得到 bronze.csv
python3 tools/unified-platform/reconcile_bronze.py \
    --kafka kafka.csv --bronze bronze.csv --gaps gaps.csv --out report.md
```

缺口分类：

| 类型 | 含义 | 是否阻断 |
|---|---|---|
| `UNEXPLAINED` | 区间内缺失且未登记 | 阻断 |
| `PENDING_GAP` | 已登记但未签字 | 阻断 |
| `SIGNED_GAP` | 已登记且签字 | 不阻断，计入统计 |
| `RETENTION_EXPIRED` | 早于 `lowWatermark`，Kafka 已过期 | 不阻断，单独列出 |

`--emit-sql` 同时输出 gap-and-islands 取数 SQL 和缺口登记表导出 SQL，
避免每个环境各写一版对账语句。

## gen_migrations.py

附录 E 是设计基线，不是变更脚本。本工具按引擎拆成可执行迁移集：

| 目录 | 引擎 | 执行方式 |
|---|---|---|
| `deploy/sql/unified-platform/ctl/` | PostgreSQL / GaussDB | Flyway、`psql -v ON_ERROR_STOP=1` |
| `deploy/sql/unified-platform/lake/` | Iceberg v2 | `spark-sql -f`（Flyway 不支持 `USING iceberg`） |

混在一起会导致"只建了一半表"，所以 C12 会在 CI 里比对表集合。

## es_cutover.py

```
python3 tools/unified-platform/es_cutover.py plan --alias traffic --target traffic_v2 --source traffic_v1
python3 tools/unified-platform/es_cutover.py readiness --es http://es:9200 \
    --alias traffic --target traffic_v2 --source traffic_v1 --mapping-version v3 \
    --stale-docs 0 --hash-sampled 500 --hash-matched 500 --attested-by 张工 --out readiness.json
python3 tools/unified-platform/es_cutover.py activate --es http://es:9200 \
    --alias traffic --target traffic_v2 --report readiness.json
python3 tools/unified-platform/es_cutover.py rollback --es http://es:9200 \
    --alias traffic --state .es-cutover/traffic.json
```

五步：bootstrap → backfill → readiness+reconcile → activate → rollback。

安全约束（都有测试兜底）：

1. **别名切换是单次 `POST /_aliases`**，remove+add 同时生效；分两次请求会出现检索真空窗口
2. `activate` 必须带 readiness 报告，且 `ok=true`、`attested_by` 非空、`mapping_version` 非空
3. `REBUILD` 域 `stale_docs` 必须为 0，`payloadHash` 抽样必须全中——缺项即判未就绪，不假装通过
4. 报告不合格或别名指向与 `--source` 不符时**拒绝执行且不改动别名**
5. 所有操作写 append-only 状态文件 `.es-cutover/<alias>.json`，可审计、可续跑

`--dry-run` 只打印请求体，不产生副作用。

## 测试

```bash
python3 tools/unified-platform/tests/test_toolchain.py
```

58 个用例，分七组：

- `TestJcs`：RFC 向量、UTF-16 键序、数字格式、NaN/Inf 拒绝、哈希排除易变字段
- `TestGeneration`：产物无漂移、Schema 自包含（无外部 `$ref`）
- `TestValidator`：16 个负向用例，每个都断言具体规则码
- `TestSpecLint`：9 个负向用例，改坏文档后必须报 `C01`/`C03`/`C04`/`C05`/`C08`/`C10`/`C11`/`C12`
- `TestMetricDiff` / `TestReconcile` / `TestMigrations`：阈值判定、缺口分类、迁移分流
- `TestEsCutover`：用桩 ES 跑通 readiness→activate→rollback，含"报告不合格必须拒绝""拒绝时不得改动别名""切换必须单次请求"

## 可执行服务

规范落地的运行侧基线在 [car-monit-lakehouse](../../car-monit-lakehouse/README.md)：
它直接消费本目录生成的 `contracts/unified-platform/json-schema/`，
共享 `jcs.py` 实现（由 `tests/test_jcs_parity.py` 保证一致），
并用 `tests/test_contract_engine_parity.py` 保证加速引擎与权威 `jsonschema` 判定一致。
服务验证入口：`cd car-monit-lakehouse && ./scripts/verify_all.sh`。

## CI

`.github/workflows/unified-platform-spec.yml` 跑四个 job，汇总为单一检查
`Unified Platform Gate`（分支保护只需指向它）：

| job | 内容 |
|---|---|
| `spec-lint` | `spec_lint.py`，上传 JSON 报告 |
| `contracts` | JCS 自检 + 契约漂移 + golden 校验 |
| `migrations` | 迁移集漂移 |
| `toolchain-tests` | 58 个用例 |

只在 `docs/unified-platform/**`、`contracts/unified-platform/**`、
`deploy/sql/unified-platform/**`、`tools/unified-platform/**` 变更时触发。

## 改契约的正确顺序

1. 改 `appendix/D-来源注册表.json` 或 `02` 文档
2. `python3 tools/unified-platform/gen_contracts.py`
3. `python3 tools/unified-platform/validate_events.py --selftest`
4. 提交注册表 + 产物；CI 用 `--check` 拦截"改了注册表没重新生成"

迁移集同理：改 `appendix/E-核心DDL.sql` → `gen_migrations.py` → 提交。


## v1.3/v1.4 新增：容量模型门禁、DDL 实跑与版本门禁

| 工具 | 解决的问题 | 对应文档 |
|---|---|---|
| `model_check.py` | 容量/成本/保留期由 `docs/unified-platform/model/platform-model.yaml` 单一事实源渲染；`--check` 拦截文档漂移、约束越界与 DDL 保留期不一致 | `v1.0/01`、`v1.0/05`、`v1.0/08`、`v1.0/sql` |
| `ddl_harness.py` | 在 **openGauss 7** 与 **PostgreSQL 18** 上执行同一份 DDL（单机剥离 `DISTRIBUTE BY`），对分区创建/删除、水位门禁、媒体分区做 12 项功能断言；引擎低于基线直接拒绝 | `v1.0/sql/01_opengauss_ddl.sql` |
| `version_check.py` | 扫描设计文档，拦截旧版本口径（Kafka 3.7+ / Redis 7 / ES 8.x / GaussDB / Iceberg 1.6+ / StarRocks 3.2+），并校验验证台的引擎下限 | `v1.0/14-版本基线与镜像清单.md` |
| `image_pins.py` | 扫描 compose / CI / 脚本里的**镜像引用本身**，要求与 `deploy/images.env` 逐字一致；解决"文档口径收敛了、yaml 里还写着 Flink 1.17.2"这类漂移 | `v1.0/14` §2.1、`deploy/images.env` |

```bash
python3 tools/unified-platform/model_check.py --check     # 容量/成本/保留期门禁（无需数据库）
python3 tools/unified-platform/model_check.py --write     # 重算并回写文档生成块
python3 tools/unified-platform/version_check.py           # 版本口径门禁
python3 tools/unified-platform/image_pins.py              # 镜像 tag 固化门禁
python3 tools/unified-platform/ddl_harness.py --dsn "$LH_OG_DSN"   # openGauss 7（目标库）
python3 tools/unified-platform/ddl_harness.py --dsn "$LH_PG_DSN"   # PostgreSQL 18（回归代理）
python3 tools/unified-platform/ddl_harness.py --embedded  # 内置 PG（仅应急，版本不足会拒绝）
```

设计要点：

- **文档里的数字是渲染结果，不是手写**：`<!-- MODEL:capacity.bom:BEGIN -->` 与 `END` 之间的表格由脚本生成，改了 YAML 不同步就失败。
- **门禁必须能失败**：`ddl_harness.py` 对 v1.2 的 DDL 会报 2 条语句失败、8 项断言失败；对 v1.3 是 0 失败、12 项全过。这个"修复前会红"的对照写在 `docs/unified-platform/reviews/v1.3-audit/03-复算与验证报告.md`。
- **GaussDB 差异不隐藏**：`--embedded` 只验证语法与函数逻辑，不验证目标库性能；`DISTRIBUTE BY` 等子句在验证时被剥离，目标库仍需 M0 现场探测。

