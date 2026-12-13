# car-monit-flink

高速公路车辆轨迹 Flink 流处理模块：**IoTDA 多源流水 → Kafka → Flink 轨迹拼接 → GaussDB / Redis / ES（Outbox）**。

本模块独立于 Spring Boot 业务工程构建（避免 BOM 冲突）。**Flink 2.2.1 + 源码级 Java 17**
（`car-monit-flink/pom.xml` 的 `maven.compiler.release=17`、`flink.version=2.2.1`），
运行时用 **JDK 21**（镜像 `flink:2.2.1-java21`）。**JDK 8/11 编不过**（`release version 17 not supported`），
准备环境请直接装 JDK 17 或 21；升级过程与实测见 [23-组件升级与造数性能影响](../docs/flink/23-组件升级与造数性能影响.md)。

---

## 1. 模块

```text
car-monit-flink/
├── flink-trail-common/      共享模型、轨迹点编解码、车牌规范化、路网字典、切分策略
│                            + search（v2 投影/ES 客户端）、cdc（ChangeEvent 契约）
├── flink-trail-job/         Flink 作业（Kafka Source → 解析 → 字典 → 聚合 → ODS/轨迹/Redis/DLQ）
├── flink-trail-cdc/         Debezium(pgoutput) / Outbox Relay → search-sync-v2 topic
├── flink-trail-search-sync/ Kafka → ES bulk 同步（外部版本、跨月删除、DLQ、checkpoint）
├── flink-trail-simulator/   Kafka 模拟生产者、批量造数、字典播种
├── flink-trail-tools/       端到端联调、一致性校验、ES 运维/回灌、地图预览、接口压测
├── deploy/sql/              建表/分区/索引/归档/Outbox（01..05，04 为 CDC 侧前置）
└── scripts/                 联调、造数、压测、校验、初始化脚本
```

## 2. 五分钟跑通（无需 Docker / GaussDB）

前置：**JDK 17+**（推荐 21）与 Maven 3.6+，`java -version` 低于 17 会在 `package` 阶段直接失败。

```bash
mvn -f car-monit-flink/pom.xml -B -DskipTests package
cd car-monit-flink
java -Dfile.encoding=UTF-8 -Xmx2g \
  -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e --duration=25 --rate=3 --out=target/e2e
```

它会启动内嵌 Kafka（真实 broker）与内嵌 PostgreSQL 15（GaussDB 兼容方言），
模拟 8 类流水 → Flink 聚合 → 落库 → 校验 → 生成地图预览。

产物：
- `target/e2e/verify-report.txt`：一致性校验报告（PASS/FAIL）
- `target/e2e/trail-map-preview.html`：30 条轨迹的 SVG 地图（离线可开）

实测结果见 [docs/flink/03-端到端验证报告.md](../docs/flink/03-端到端验证报告.md)。

## 3. 生产部署

```bash
# 1) 初始化数据库
PGHOST=... PGUSER=gaussdb PGPASSWORD=*** PGDATABASE=RuoYi ./scripts/init-db.sh

# 2) 提交作业
flink run -c com.ruoyi.flink.job.TrailPipelineJob \
  flink-trail-job/target/flink-trail-job-1.0.0.jar \
  --kafka.bootstrap.servers=kafka1:9092 \
  --jdbc.url='jdbc:postgresql://gaussdb:5432/RuoYi?currentSchema=jl_data01' \
  --jdbc.username=gaussdb --jdbc.password=*** \
  --job.parallelism=4 --job.state.backend=rocksdb \
  --job.checkpoint.dir=hdfs:///flink/checkpoints/trail \
  --redis.enabled=true --redis.host=redis1
```

详细参数、监控、故障处理见 [docs/flink/02-部署与运行手册.md](../docs/flink/02-部署与运行手册.md)。

## 4. 关键设计（与 v2 设计文档的差异）

| 主题 | v2 设计 | 本实现 | 原因 |
|---|---|---|---|
| 轨迹点契约 | 无经纬度 | 含 lon/lat/桩号/路段/机构 | 否则地图无法绘制 |
| 轨迹身份 | trajectory_id + version_uuid | `cid` = md5(车牌+首点)，服务表只存最新版 | 现网表无版本列，多版本会导致查询重复 |
| 去重 | keyBy(eventId) | 车牌 keyed state 内 MapState | 避免每条流水一个 key 的状态爆炸 |
| 乱序 | pending 队列 + 60s 重试 | 有序点集二分插入 + 幂等重发 | 消除队列溢出/丢点风险 |
| 切分 | 仅 7 天断链 | 出口闭合 + 7 天断链 + 7 天时长 + 点数上限 | 否则通勤车辆多天行程被合并 |
| 字典 | Redis 启动快照 | DB 优先 + 本地快照兜底 + 广播增量 | Redis 是缓存，不可作为正确性依赖 |
| 服务区抓拍 | 标记"无来源表" | 接入 `ods_cxzt_fwqclls` | 现网 DDL 已存在 |
| 原始归档 | 无 | `ods_raw_event_archive` 全量 JSON | Kafka 保留期不足以支撑 30 天重建 |
| Redis 故障 | 不吞异常 | 重试后告警，不 fail job | 缓存不可用不应阻断事实写入 |
| `trailtype` 口径 | 未定义 | 可配置策略，默认 `cross-province`（两端同属本省=1，否则 0） | 现网 682 条样本反推：两端同省才标 1，跨省标 0 |
| 重发删除窗口 | 单日 DELETE | `[day-3d-maxTrip, day+1d+3d)` 窗口删除 | 跨天行程重发时旧行不在当日分区，只删当日会留脏数据 |
| Outbox 幂等 | 无约束 | `event_id` 唯一索引 + `ON CONFLICT DO NOTHING` | At-least-once 重放不应产生重复同步事件 |

完整评审见 [docs/flink/00-架构评审与实现决策.md](../docs/flink/00-架构评审与实现决策.md)。

## 5. 文档索引

| 文档 | 内容 |
|---|---|
| [00-架构评审与实现决策](../docs/flink/00-架构评审与实现决策.md) | 15 个设计问题的分析与替代方案 |
| [01-数据契约与轨迹点格式](../docs/flink/01-数据契约与轨迹点格式.md) | Kafka 信封、8 类来源映射、trailpoints 契约 |
| [02-部署与运行手册](../docs/flink/02-部署与运行手册.md) | 配置、提交、监控、故障处理 |
| [03-端到端验证报告](../docs/flink/03-端到端验证报告.md) | 实测数据与校验口径 |
| [04-造数与压测](../docs/flink/04-造数与压测.md) | 千万级造数、接口压测方法 |
| [05-CICD](../docs/flink/05-CICD.md) | GitHub Actions 流水线与门禁 |
| [06-任务现状与交接](../docs/flink/06-任务现状与交接.md) | 完成度、未完成事项、代码地图、接手步骤 |
| [07-WSL环境与服务清单](../docs/flink/07-WSL环境与服务清单.md) | 本机 WSL 中间件（openGauss/Kafka/Redis/ES）与接真实环境的跑法 |
| [08-实机全链路与千万级压测报告](../docs/flink/08-实机全链路与千万级压测报告.md) | 独立 Kafka/PG/Redis/Flink 集群全链路实测 + 千万级造数与查询基线 |
| [09-工作记忆](../docs/flink/09-工作记忆.md) | 环境快照、断点续跑、踩坑清单、未验证假设 |
| [10~18 号专题文档](../docs/flink/) | CDC v2、对账工具、生产级测试、造数调优、冷热分区等逐轮实测与缺陷报告 |
| [19-造数性能优化与列存调优](../docs/flink/19-造数性能优化与列存调优.md) | 分批提交下沉 writer、列存压缩、同条件 A/B |
| [20-openGauss造数优化与全链路重测](../docs/flink/20-openGauss造数优化与全链路重测.md) | openGauss 7 造数对照、BUG-26~32、全链路重测 |
| [21-PG19造数与性能优化](../docs/flink/21-PG19造数与性能优化.md) | PG19 COPY BINARY、逐列一致性校验、FREEZE 并行化负结果 |
| [06 §24 合并收尾](../docs/flink/06-任务现状与交接.md) | gauss7 远端五提交与本地 PG19 两提交的合并过程与证据 |

## 6. 测试与压测

```bash
# 单测（车牌/编解码/时间/切分/解析/trailtype 策略）
mvn -f car-monit-flink/pom.xml test

# 1) 内嵌端到端：内嵌 Kafka + 内嵌 PG，无需任何中间件
./scripts/run-local-e2e.sh 40 4

# 2) 真集群全链路：docker compose 起 PG/Kafka/Redis/Flink，跑作业 + 模拟器 + 校验
./scripts/full-link-test.sh --fresh --duration=60 --rate=10 --parallelism=2

# 3) 接口压测（矩阵：1d/7d/31d/365d × 8/32/64 并发）
./scripts/api-loadtest.sh --base-url='http://127.0.0.1:8080' --quick

# 4) SQL 基线（EXPLAIN ANALYZE：精确/全模糊/纯时间/分区裁剪）
./scripts/perf-sql.sh

# 5) 本地 CI 全流程（actionlint → mvn verify → e2e → 可选全链路/压测）
./scripts/ci-local.sh --with-full-link

# 生产数据一致性校验
JDBC_URL=... ./scripts/verify.sh

# 字典播种（真实 DB → Kafka 广播主题）
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar seed-dict \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password='***' --kafka-bootstrap=127.0.0.1:9092

# 目标库兼容性自检（临时 schema 跑全部 DDL + text[]/upsert/分区/unnest，跑完即删）
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar dbcheck \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/RuoYi' --jdbc-user=gaussdb --jdbc-password='***'

# 任意 SQL（查计划/查计数，复用同一 JDBC 栈，验证 GaussDB 驱动行为）
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar sql \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password='***' \
  --sql='SELECT count(*) FROM zdata_trail_fitting'
```

## 7. 已知限制

- **`trailtype` 已可配置**：默认 `--trail.type.policy=cross-province`（两端省码相同且等于
  `--trail.type.home-province`（默认 36）=1，否则 0）；如需旧口径可切 `completeness`（有完整出入口=1）。
  该默认值由现网 682 条 `zdata_trail_fitting` 样本 + `ZdataTrailTracksMapper.xml` 语义反推，
  上线前仍需业务确认一次，但不再阻塞联调；
- GaussDB 专有语法/驱动行为需在目标环境复核（本机用 PostgreSQL 15 验证，`dbcheck` 可一键自检）；
- 轨迹版本链未落在服务表（服务表只保留最新版），版本追溯依赖 Outbox/独立版本表；
- 遗留信封的 UPDATE 修正会被去重丢弃（已打标并计入指标），修正流需后续迭代；
- 服务区抓拍按 `ods_cxzt_fwqclls` 接入，字段映射需与现场核对；
- 千万级造数在 8 GB cgroup 的沙箱里必须降内存跑（PG `shared_buffers=768MB`、生成器 `-Xmx1800m`、
  `--bulk-index-mode=true` 先删索引再 COPY），生产环境按 32 GB+ 直接跑即可，实测吞吐见 08 报告；
- **车辆池**：`--vehicle-pool`（默认 20 万）决定同一车牌重复出现多少次。设得太小会让
  「按车牌查询」变成高频热点（一块车牌几十万行），设得太大又退化成「一块车牌一条记录」。
  1000 万行程 / 20 万车 ≈ 50 趟/车/90 天，与 402 门架的路网规模相称；
- **ES 二次索引消费者**：v2 链路已落地并实测（`search_sync_outbox_v2` → `OutboxRelay` → Kafka →
  `SearchSyncJob` → ES 8.11）。事务内写 outbox、`sourceSeq` 作外部版本、`external_gte` 吸收重复与乱序，
  跨月改时间会先发 `D`（旧月）再发 `U`（新月）。单机验证：`EsBulkSinkIT` 5/5、本地 E2E `verify` 全项 OK；
  生产部署仍需 `deploy/sql/05-outbox-v2.sql` + `04-cdc-v2.sql`（见 §17）。
- **交付状态**：9 张表各 1000 万行已造好（`ruoyi` 库，9000 万行 / 73 GB，SQL 基线已测）；
  车辆池版本（`gen10m2` 库）已重造完成并复测，结论不变。GitHub Actions **已在 GitHub 真实触发并通过**
  （`flink-ci` 的 JDK 17 单测与内嵌 e2e、`flink-full-link` 的 service container 全链路，全部 job 绿；
  Flink 2.2.1 起 JDK 8/11 双矩阵已收成单 17），细节见 [05-CICD](../docs/flink/05-CICD.md) 与
  [06-任务现状与交接](../docs/flink/06-任务现状与交接.md)。
