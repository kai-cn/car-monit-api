# 评估：`car-monit-api-jdk17` 是否并入 `unified-lakehouse-v1` 基线

> 评估对象：`kai-cn/car-monit-api` 分支 `car-monit-api-jdk17`（HEAD `b962832b`）
> 基线：`docs/unified-lakehouse-v1` + T-00（`a607d550`）
> 评估日期：2026-12-11　｜　评估方式：读代码 + **实跑试合并与全量门禁**

---

## 结论

**要做这次升级，但不要 `git merge` 这个分支。**

三句话版本：

1. 这个分支的价值很高——它把 Spring Boot 从 2.7.18 拉到 4.1.2 并实机跑通过，是现成的参考实现；
2. 但它的提交历史里混着另一条议程（k3s 自建 CI、native image、多语言 parity），直接合并会把那套基础设施一起搬进基线，还会**回退一次已经做过的安全加固**；
3. 正确做法是**以它为参考、在当前基线上做一次受控移植**（只搬升级本体，约 84 个文件），并且**必须排在 T-02 之前**。

推荐动作：新增 **T-00b「Boot 4 / JDK 21 移植」**，5 人日，与 T-01 并行，作为 T-02 的硬前置。**用户已决定落 21**；实施证据与两个 Flink 作业的取舍见 `决策-JDK21与Flink作业取舍.md`。

---

## 一、先纠正一个前提：这不是"JDK 升级"

分支名叫 `jdk17`，实际做的是 **Spring Boot 2.7.18 → 4.1.2**，跨了 Boot 3 和 Boot 4 两个大版本。JDK 只是顺带的。

| 组件 | 基线（现在） | 分支（升级后） | 变更性质 |
|---|---|---|---|
| JDK | 1.8 | **17** | 字节码 52 → 61 |
| Spring Boot | 2.7.18 | **4.1.2** | 跨 2 个大版本 |
| Spring Framework | 5.3.39 | **7.0.10** | 大版本 |
| Servlet | `javax.servlet` 4.0 | **`jakarta.servlet` 6.1** | **包名全改** |
| Jackson | 2.13（`com.fasterxml`） | **3.1.7（`tools.jackson`）** | 大版本 + 包名 |
| Spring Security | 未引入（Boot 2.7 对应 5.7） | **7.x** | T-02 要按这个写 |
| Kafka 客户端 | spring-kafka 2.8.11 | **4.1.2** | 大版本 |
| MyBatis-Plus | 3.5.5 | 3.5.18（Boot4 专用 starter） | 专用适配 |
| Flink（API 内嵌 Job） | 1.13.2（Scala 2.11） | **1.20.3** | 大版本，1.13 不支持 JDK 17 |

**这意味着什么**：凡是写 Spring Security、写 Jackson 序列化、写 `javax.*` 的代码，升级后都要重写一遍。T-02（身份桥）正好是这三件事的交集。

---

## 二、分支的真实状态

| 维度 | 实测值 | 说明 |
|---|---|---|
| 相对基线 | **+89 / −518** | 分叉点在 `55b03ddf`，落后基线 518 个提交 |
| 相对分叉点改动 | 128 文件 / +16475 −876 | 其中 10195 行是一个 native-image 元数据文件 |
| Java 改动 | 78 文件，70 处 `javax→jakarta` | 62 个在 `base/service`，但只 +102/−132 行，属外科手术式 |
| 分支自己的 CI | 18 个 check：**10 绿 / 2 红 / 6 跳过** | `Master Gate` 红；抽查最近 6 个提交全红 |
| 红在哪 | `python / python 3.12 (gates)` | 多语言 parity 门禁，**不是** Java 编译 |
| Java 侧构建 | `build (api, 25, linux)` 绿、`image java` 绿 | 说明 Boot 4 迁移本身是通的 |
| 测试 | 全仓仅 **4 个测试类** | 且**没有任何 `@SpringBootTest`** |
| 迁移文档 | `docs/v3/springboot4-migration.md` | 写得很好：踩坑 9 条、实机验收、回滚方案 |

**两个正面信号**，值得为它背书：

- 文档第 7 节写明「**无 DDL/DML 变更**，回滚只需换回旧制品」——这是本次升级最重要的性质：**可逆**。
- 文档第 3 节列了 9 个真实踩坑（`ListenableFuture` 被移除、`RedisCacheWriter` 接口扩方法、Orika 在 JDK 17 需要 `--add-opens`、druid wall 拦截 `WHERE 1 = 1` 的开关名写错），这些是花钱买不到的经验。

---

## 三、我做的验证（不是纸面推演）

在独立 worktree 里对当前基线做了**试合并**，把冲突全部解掉，然后跑全量门禁：

| 步骤 | 结果 |
|---|---|
| `git merge` | **21 个冲突文件** |
| 分类 | 14 个属分支的无关议程（k3s / native-image / parity / dbupgrade）→ 取基线<br>**7 个是升级本体** → 逐个手工合并 |
| `mvn -DskipTests clean package`（JDK 17.0.21） | **BUILD SUCCESS**（4 模块） |
| `mvn -pl pro-business-api -am test` | **24 tests OK** |
| `mvn -f car-monit-flink -pl flink-trail-archive -am test` | **112 + 3 tests OK** |
| `spec_lint.py` | **PASS, errors=0** |
| `test_toolchain.py` | **61 tests OK** |
| `gen_migrations.py --check` | **OK** |
| `model_check.py --check` | **通过** |

原型已固化为本地分支 **`prototype/boot4-port`**（单提交快照，97 文件 / +11702 −516；其中 84 个是升级本体，2 个 native-image 元数据属分支另一条议程，应剔除）。**未推送**。

> 换句话说：**这件事在技术上没有拦路虎，真正的成本在"收尾"而不是"合并"。**

---

## 四、直接合并的五个风险（按严重度排序）

### 1. 会回退一次已经做过的安全加固 ⚠️ 最严重

基线有提交 `25045d72 security(v3): parameterize plaintext secrets + harden workflows for public repo`，把 `application.yml` 里的生产地址改成了环境变量注入：

| 位置 | 基线（已加固） | 分支（合并会带回） |
|---|---|---|
| `rediscluster.clusterNodes` | `${REDISCLUSTER_CLUSTERNODES:127.0.0.1:7000}` | `${REDISCLUSTER_CLUSTERNODES:**36.200.31.15:22400**}` |
| `sysbaseUrl` | `${SYSBASE_URL:http://127.0.0.1:8080/prod-api}` | `${SYSBASE_URL:http://**223.84.150.189:26066**/prod-api}` |
| JDBC | 已注释掉 | 注释里仍有 `172.30.100.109` |

分支落后 518 个提交，它**不知道**这次加固发生过。盲合并 = 把公网 IP 写回仓库。我在试合并时已经拒绝了这三处（取基线），但这说明**合并必须逐块审查，不能 `-X theirs` 了事**。

### 2. 会制造一个设计未覆盖的"双 Flink"

| 位置 | 基线 | 合并后 |
|---|---|---|
| `car-monit-flink/`（独立 reactor，轨迹拼接主链路） | Flink **2.2.1** | Flink **2.2.1** |
| `pro-business-api` 内嵌 `VehicleTrackFlinkJob` | Flink **1.13.2** | Flink **1.20.3** |

合并后仓库里会同时存在两个 Flink 大版本，而设计文档（`01-概要设计`、`02-详细设计`）**从未提及** API 里这个 Job 的归属或退役计划。分支文档自己也写了「后续若要升到 Flink 2.x，需把 `SourceFunction`/`SinkFunction` 改为新 API」。

这不是升级引入的问题，是**合并会把它暴露出来**——必须同时补一条 ADR 定归属，否则 T-05/T-09 的人会以为轨迹链路只有一个 Flink。

### 3. ES 客户端口径与基线冲突

分支把 ES 客户端钉在 `7.17.0`，注释写「按服务端 7.x 对齐」；而基线 `14-版本基线与镜像清单` 明确 **ES 服务端 9.5.7**。

两套口径都对不上：HLRC 7.17 连 ES 9 是不受支持组合，而 ES 8 起已移除 HLRC。这条**升级不解决、合并也不解决**，但合并后会被当成"已对齐"而掩盖。建议单开一个 P1 任务评估换 `elasticsearch-java` 客户端。

### 4. ADR-062 的 Java 8 约束会被静默覆盖

T-00 刚定的 ADR-062：`unified-contract` 产出 **Java 8 字节码（major 52）**，理由是 API 在 JDK 8、Flink 在 JDK 17，取最低公共分母。

试合并后实测：根 pom 的 `<release>${java.version}</release>` 会覆盖模块自己的配置，`unified-contract` 变成 **major=61**。

这**不是 bug**（两边都 ≥17 了，放宽是对的），但必须是**显式决策**——ADR-062 里已经写好了触发条件：「若 `pro-business-api` 整体升到 JDK 17+，可放宽到 Java 17；但仍需保持零依赖」。移植时必须一并改 ADR + `unified-contract/README.md`，否则下一个人会以为约束还在。

### 5. "能编译"不等于"能启动"

分支**没有任何 `@SpringBootTest`**，24 个单测全是纯逻辑（`TrafficTimeUtils`、`DimensionCodeResolver` 之类）。Boot 2→4 的风险恰恰集中在自动装配和 Bean 装配上——这块**零覆盖**。

分支文档也承认：「完整 Spring Boot 启动仍依赖外部 DB/Redis/Kafka，只在实机验收覆盖，CI 不重复拉起」。

另外试合并时发现一处**会静默失效**的配置：`.github/workflows/readonly-parity-cloud.yml` 里有 8 处 `--spring.redis.host/port` 命令行覆盖，Boot 3 起前缀改为 `spring.data.redis.*`，这些参数会**静默不生效**（当前默认值恰好也是 `127.0.0.1:6379`，所以测试照样绿）。

---

## 五、不升级的代价（为什么不能拖到最后）

| 事实 | 影响 |
|---|---|
| Boot 2.7.18 是 2.7 线**最后一个 OSS 版本**（2023-11），此后该线不再有安全补丁 | 要新增公网 Portal（T-07）和身份桥（T-02），底子是停更的框架 |
| Spring Framework 7 / Boot 4 **最低要求 JDK 17** | JDK 8 已是无法回头的遗留基线 |
| 25 个任务里 **11 个要改 Java 代码**（T-01/02/03/04/07/08/10/12/16/17 等），合计约 **64 人日** | 升级做晚了，这 64 人日的产出都要在新栈上重测 |
| **T-02 是重灾区**：Spring Security 5.7 → 7，`WebSecurityConfigurerAdapter` 已移除，`authorizeRequests`/`and()` 链式写法已废弃 | 现在按 Boot 2.7 写 T-02，升级后基本等于重写 |
| 设计文档有 **6 篇 13 处**写死「Java 8 / Spring Boot 2.x」（`README`、`01-概要设计`×4、`02-详细设计`、`11-架构复核`、`15-工程决策记录`×4、`write-domains`×2） | 拖越久，这些口径错得越深 |

**关键判断**：升级本身不产生业务价值，它的价值是**让后面 64 人日的 Java 工作不白做**。所以它不是"技术债清理"，是**排期约束**。

---

## 六、三个方案对比

| | A. 直接 merge 分支 | **B. 受控移植（推荐）** | C. 等功能做完再升 |
|---|---|---|---|
| 工作量 | 1 人日 | **5 人日** | 12+ 人日（要重测 11 个 Java 任务） |
| 带回无关议程 | ❌ k3s/native-image/parity 全进 | ✅ 只搬升级本体 | — |
| 安全加固回退 | ❌ 需人工逐块拦 | ✅ 天然不发生 | — |
| 双 Flink | ❌ 无 ADR | ✅ 同时补 ADR | ❌ 更晚 |
| CI 状态 | ❌ 继承红的 Master Gate | ✅ 自己控制 | — |
| 与 8 路并行冲突 | ❌ 撞 7 个文件 + 21 处冲突 | ✅ 一次性改完再开波次 | ❌ 撞 11 个 Java 任务 |
| 可回滚 | ✅ 无 DDL | ✅ 无 DDL | ✅ |

**A 唯一的好处是快，但它把 4 个需要决策的问题变成了既成事实。** 而 B 只比 A 多 4 人日。

---

## 七、推荐的执行路径：T-00b

插在 **T-01 之后、T-02 之前**，与 T-01 并行不冲突（T-01 只写 `unified-contract/**`，T-00b 只写 pom / `base/**` / 配置）。

| 步骤 | 内容 | 人日 |
|---|---|---|
| 1 | 从 `prototype/boot4-port` 取升级本体（84 文件），剔除 native-image 元数据与 k3s 文档 | 0.5 |
| 2 | 修 5 个风险项：保留基线的 env 注入、补双 Flink ADR、改 ADR-062、改 8 处 `spring.redis`、更新 6 篇文档 13 处口径 | 1.5 |
| 3 | 补 **1 个 `@SpringBootTest` 上下文冒烟**（`webEnvironment=NONE` + 排除外部依赖），这是唯一能防"编译过但起不来"的手段 | 1 |
| 4 | 部署面：Dockerfile `temurin-8 → 17`、systemd/k8s 的 `JAVA_OPTS` 加 `--add-opens=java.base/java.lang=ALL-UNNAMED`（Orika 反射，缺了启动即挂） | 0.5 |
| 5 | 回归：Java 24 单测 + Flink 115 测 + lakehouse 156 测 + 4 个 python 门禁 + `spec_lint` | 1 |
| 6 | 真机启动验收（照分支文档 §5 的口径：openGauss + Redis + Kafka 各起一份） | 0.5 |

**验收门禁**（缺一不可）：

```
mvn -B -DskipTests clean package                       → SUCCESS
mvn -pl pro-business-api -am test                      → 24 tests OK
mvn -f car-monit-flink/pom.xml -pl flink-trail-archive -am test → 115 tests OK
python3 tools/unified-platform/spec_lint.py            → PASS errors=0
python3 tools/unified-platform/tests/test_toolchain.py → 61 tests OK
grep -r "36.200.31.15\|223.84.150.189" .               → 0 命中
grep -rn "spring\.redis\." .github scripts             → 0 命中
```

---

## 八、需要你拍板的三件事

### 1. 落 JDK 17 还是 21？（已决策：21）

| | 17 | 21 |
|---|---|---|
| 与分支主线关系 | **分支主线**（21/25 是它的派生，文档原话「只差 `java.version`」） | 派生 |
| 与设计基线关系 | 与 `flink:2.2.1-java21` 不一致 | **一致，全平台单 JDK** |
| 移植差异 | 基线 | 多 11 个文件（`application.yml` 25 行、`logback` 14 行、Dockerfile、`_java.yml`） |

**决策：直接落 21**。17→21 在分支上只是 `java.version` 一行变更；已在 Temurin 21 上重跑：BUILD SUCCESS（218 源文件 `release 21`）、25 tests OK。两个分支是并行重放关系（互有 84/85 提交），jdk21 分支夹带的 Forest 重启用/logback 硬编码/247 个 `.class` 一律不采纳。详见 `决策-JDK21与Flink作业取舍.md`。

### 2. `VehicleTrackFlinkJob` 归谁？

三个选项：**(a)** 留在 API、钉 1.20.3、写 ADR 说明它是过渡态；**(b)** 迁进 `car-monit-flink`、统一 2.2.1、API 侧删代码；**(c)** 直接下线。

分支选了 (a) 且未留 ADR。**建议 (a) + 补 ADR**，因为 (b) 要重写 Source/Sink API，属于 T-05 的范围，不该由升级来背。

### 3. 是否接受"无上下文测试"作为合并门槛？

分支的立场是「启动验收只在实机做，CI 不拉起」。但基线马上要 8 路并行，任何一路改坏 Bean 装配都不会被 CI 拦住。

**建议加一个最小上下文冒烟测试**（步骤 3，1 人日）。这不是给升级加的，是给并行开发加的保险。

---

## 附：本次评估的产物

| 文件 | 内容 |
|---|---|
| 本报告 | 决策依据 + 五个风险 + 执行路径 |
| `prototype/boot4-port`（本地分支） | 试合并快照，可 `git show --stat` 查看；**未推送** |
| `tasks/agent-briefs.md` §卡 A-平台 · T-00b | 可直接投喂 agent 的任务卡（含写域、禁止项、可失败的反证验收） |
| `tasks/backlog.csv` | 已插入 T-00b，并标注 T-02 的依赖变更 |
