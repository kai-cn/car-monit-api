# 决策补充：落 JDK 21 · 两个 Flink 作业的取舍 · 上下文冒烟的利弊

> 接续 `评估-Boot4升级是否合并.md`。三件事都已实跑验证，不是纸面推演。
> 验证环境：Temurin 21.0.13.1+2，原型分支 `prototype/jdk21-port`（本地，未推送）。

---

## 一、落 21：已做，不是"建议"

上一轮建议先落 17、再单独跟进 21。你决定直接落 21，我照办并**重新实跑了一遍全链路**，结论是：**21 没有引入额外变量，可以直接落**。

### 1.1 为什么 21 是安全选择

`car-monit-api-jdk17` 与 `car-monit-api-jdk21` **不是主从关系，而是两条并行重放的分支**：merge-base 为 `f9ebb6a0`，互有 84/85 个提交，同一天（2026-11-21）以几乎相同的提交序列各自重放。jdk21 分支 pom 注释原话："升级到 JDK 21 时只需修改 `java.version`"。

所以 **17→21 的实质变更只有一行 `<java.version>`**，其余差异是两条分支各自夹带的无关议程：

| jdk21 分支相对 jdk17 的差异 | 性质 | 本次是否采纳 |
|---|---|---|
| `java.version` 17→21、CI/Dockerfile 换 21 | 升级本体 | ✅ 采纳 |
| Forest 重新启用（pom 加 `forest-spring-boot3-starter` + 新接口 + yml 反注释） | jdk17 分支做过"移除 Forest"加固（`5cb7e926`），jdk21 分支没有 | ❌ 拒绝 |
| logback 把 `${LOG_ROOT_LEVEL:-error}` 改死为 `ERROR` | 丢掉环境变量注入能力 | ❌ 拒绝 |
| 247 个 `.class` 提交进 `src/main/resources`（pulsar shade 的 xz 类）+ 2 个 `dependencies.txt` | 构建产物泄漏 | ❌ 拒绝 |
| k3s 文档删除、native 相关配置 | 无关议程 | ❌ 拒绝 |

**关键判断**：不要 checkout `car-monit-api-jdk21`。它比 17 分支多带了四类回退，其中 Forest 那条是直接推翻 jdk17 分支已有的加固。正确做法是在已验证的 JDK 17 试合并成果上，只改那一行版本 + CI + Docker。原型分支 `prototype/jdk21-port` 就是这么做的。

### 1.2 实跑证据（Temurin 21.0.13）

| 命令 | 结果 |
|---|---|
| `mvn -B -ntp -DskipTests clean package` | **BUILD SUCCESS**，4 模块，218 个源文件以 `release 21` 编译 |
| 字节码版本 | `major=65`（Java 21）；`unified-contract` 从 52 变 65 |
| `mvn -pl pro-business-api -am test -DskipTests=false` | **25 tests OK**（原 24 + 新增冒烟 1） |
| `java --add-opens=java.base/java.lang=ALL-UNNAMED -jar ...` | 启动到数据源初始化才因无 DB 失败——说明类装配、AOT registrar、druid/dynamic-datasource 自动配置在 21 上都正常 |

**顺带修掉的 CI 坑**：基线 `_java.yml` 写死 `dnf install java-1.8.0-openjdk-devel`，而 pom 现在是 `release=21`。若不改，`pr.yml`/`master.yml`/`release.yml` 这三个入口会在 CI 上**必然失败**（编译器报 release 21 不被 JDK 8 支持）。已把四个 workflow 的 `jdk-version` 统一切到 21，并采用分支验证过的 `java-${{ inputs.jdk-version }}-openjdk-devel` 写法。

### 1.3 需要同步修改的口径

T-00b 的所有描述从"JDK 17"改为"JDK 21"：

- `pom.xml` `<java.version>21</java.version>`，Dockerfile `temurin-21`
- ADR-062 从"Java 8 字节码（major 52）"改为"Java 21（major 65），零依赖约束保留"
- 设计文档 6 篇 13 处「Java 8 / Spring Boot 2.x」口径改为 21
- `unified-contract/README.md` 的 Java 8 描述

原型分支 `prototype/jdk21-port` 已包含前两项，后两项留给 T-00b 的 owner 收尾（属于他的写域）。

---

## 二、两个 Flink 作业：不是"新旧两版"，是两条完全不同的链路

结论前置：**`VehicleTrackFlinkJob` 不只是老版本，它是"文档声称能跑、代码其实不产出"的骨架。不要迁移它，不要和它做双跑对账——应该在切换窗口内删除。**

### 2.1 事实对照

| 维度 | `TrailPipelineJob`（`car-monit-flink`，Flink 2.2.1） | `VehicleTrackFlinkJob`（`pro-business-api`，Flink 1.13→1.20） |
|---|---|---|
| 代码规模 | 203 行主类 + 12 个职能类（source/sink/function 分层） | 640 行单文件，全部逻辑塞在静态内部类 |
| Kafka 入口 | **单一** raw topic，一次消费分支写 ODS + 轨迹 | 两个 topic（CDC + 设备直连），各消费一遍 |
| Kafka API | `KafkaSource` + `fromSource`（Flink 1.14+ 新 API） | 基线 `FlinkKafkaConsumer`（1.18 已移除）；分支才勉强换成 `KafkaSource`，字典源仍是 `SourceFunction` |
| Sink API | `sinkTo(...)`（新 API） | `addSink(SinkFunction)`（旧 API） |
| 字典 | **启动快照 + 广播增量**，不依赖 Redis 可用性 | `DictionarySourceFunction` 每 10 分钟 `ctx.collect(new HashMap<>())`——**永远是空字典** |
| 输出 | ODS JDBC、轨迹 JDBC（幂等 upsert）、Redis 实时、Kafka DLQ | `TrailResultSink.invoke()` 只 `log.info`——**不写 Redis、不写 GaussDB** |
| 事件时间 | 显式 watermark + bounded out-of-orderness + idleness | 无 watermark，全部 processing time |
| 坏数据 | `INVALID_TAG` / `LATE_TAG` → DLQ | 无 DLQ；静默丢弃 |
| 状态恢复 | 每个算子有 `.uid(...)`，checkpoint 重放稳定 | 无 `uid`——拓扑一改状态即失效 |
| 参数 | `PipelineOptions.fromArgs()`，可配置 | 硬编码常量：`127.0.0.1:9092`、topic 名、7 天/30 天阈值 |
| 测试 | 3 个测试类，且 `build(env, options)` 抽出便于同 JVM 联调 | **0 个测试** |
| 外部引用 | `E2ECli` / `RealE2ECli` 调用 | 全仓 0 引用（Go/Rust 迁移文档明确标"不移植"） |

### 2.2 一个必须纠正的文档错误

`docs/flink/00`、`docs/flink/02`、`docs/flink/06`、`.workbuddy/memory/MEMORY.md` 都写着旧作业"**Redis + GaussDB 双写**"，并据此要求"上线前必须停旧作业，否则两条链路同时写会互相覆盖"。

**但代码里根本没有写库**：`TrailResultSink` 只有一行 `log.info`，字典源返回空 Map。也就是说：

- "双写冲突"在**当前代码层面不成立**——旧作业不会覆盖任何东西
- 它仍会被打包进 Boot fat jar（基线 pom 的 flink 依赖是 compile scope，不是 provided），native 构建必须靠 `-Pnative,native-flink-exclude` 把它排除，否则引用 provided 的 Flink 类直接炸
- 它占着 `pro-business-api/pom.xml` 里 5 个 Flink 1.13/Scala 2.11 依赖，这正是 Boot 4 升级时最麻烦的部分

文档警告可能是针对**早期真实部署过的版本**（历史遗留），不是当前仓库里的这份骨架。但无论哪种解释，结论一致：**这个类是死代码**。

### 2.3 处置建议

1. **不要迁**。Go/Rust 迁移文档已经判定"不移植、独立运行时"，本次不要反复横跳。
2. **不要双跑对账**。拿一个只打日志的作业做影子对比没有意义。
3. **在 T-00b 里删除**：连同 `pro-business-api/pom.xml` 的 5 个 Flink 依赖、native profile 的 `native-flink-exclude` 一起清掉。这样 Boot 4 升级少一个变量，fat jar 也能瘦身。
4. **顺带修文档**：把三篇 docs/flink 里的"Redis + GaussDB 双写"改成"骨架实现，只打日志；已于 T-00b 删除"，避免下一个人继续按错误的切换手册操作。
5. **Flink 版本归属**：删掉旧作业后，"双 Flink"问题自动消失——只剩 `car-monit-flink` 的 2.2.1，无需再加 ADR 裁决两个版本并存。

> 如果你的生产环境确实还在跑旧作业（仓库外的部署），那删除前需要先确认该进程已停；这属于运维动作，不是代码动作。

---

## 三、上下文测试：接受还是补一个

### 3.1 先把"无上下文测试"的现状说清楚

全仓 **0 个 `@SpringBootTest`**；`pro-business-api` 的 24 个单测全是纯逻辑类（查询构造、时间工具、维度翻译等）。分支文档的原话是"完整 Spring Boot 启动依赖外部 DB/Redis/Kafka，仅在本机实机验收中覆盖，CI 不重复拉起"。

### 3.2 我实测了补一个的成本

写了一个 `ContextSmokeTest`：`@SpringBootTest(webEnvironment=NONE)` + mock `DataSource` + 排除 6 个自动配置。**结果：1 test / 4.97s 通过**；全量 25 tests OK。

调试过程暴露了它的真实价值：

- 第 1 次跑：`DruidDataSourceAutoConfigure` 找不到 JDBC URL → 注入 mock DataSource 解决
- 第 2 次跑：RocketMQ producer 缺 `DefaultMQProducer` → 保留自动配置 + 给 name-server 占位地址解决
- 第 3 次跑：**`No bean named 'kafkaListenerContainerFactory'`** → 因为我排除了 `KafkaAutoConfiguration`，而项目里有 `@KafkaListener`。这类**装配断裂正是纯单测永远抓不到、启动才会炸**的问题。

### 3.3 利弊

| | 无上下文测试（现状） | 补 1 个冒烟（推荐） |
|---|---|---|
| CI 时长 | 24 tests ≈ 1s | +5s，可忽略 |
| 外部依赖 | 无 | mock + 排除自动配置，仍无真实中间件 |
| 能抓什么 | 纯逻辑 bug | Bean 装配断裂、配置前缀失效（如 `spring.redis`→`spring.data.redis`）、自动配置类名变更、AOT registrar 副作用 |
| 抓不到什么 | 装配问题全部 | 真实 DB/Redis/Kafka 交互、SQL 正确性、网络故障 |
| 维护成本 | 0 | 升级 Spring Boot / 换 starter 时可能需要调排除清单 |
| 噪音 | 0 | 后台 `@Scheduled` 任务会打 8 处连接失败 ERROR 日志（**不影响通过**） |

### 3.4 结论

**补，但只补一个，且必须能红。** 我的验收卡里已经写了反证要求：把某个 Bean 定义改坏，冒烟必须失败。理由：

1. T-02 要引入 Spring Security 7 + JWKS + org scope 求交，这是**装配密集型**改动。按 Boot 2 的写法写 `SecurityFilterChain`，编译能过但运行时可能不生效——只有上下文测试能兜住。
2. 8 路 agent 并行改同一个 Spring 上下文，任何一个把自动配置排除错、把 Bean 命名撞了，纯单测全绿也照常上线。
3. 5 秒的代价换一个"应用能装配起来"的信号，在并行开发期是便宜的保险。

**不建议做**的是把真实 DB/Redis/Kafka 拉进 CI：那会把 5 秒变成 5 分钟 + 一堆 flaky，且这些依赖的连通性应交给已有的 e2e/self-hosted CI，不是单元测试层。

---

## 四、对清单的净改动

| 文件 | 改动 |
|---|---|
| `tasks/backlog.csv` | T-00b 标题/交付物/验收口径 JDK 17→21；交付物加"删除旧 Flink 作业" |
| `tasks/agent-briefs.md` | T-00b 任务卡同步改 21，加删除旧作业与上下文测试配方 |
| `unified-lakehouse-v1-架构梳理与任务拆解.md` | T-00b 行改 21，Flink 归属结论更新 |
| `评估-Boot4升级是否合并.md` | 拍板段落改为"已定 21"，指向本报告 |
| `repo` 分支 | 新增 `prototype/jdk21-port`（本地，未推送） |
