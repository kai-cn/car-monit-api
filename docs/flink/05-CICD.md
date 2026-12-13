# CI/CD 说明

- 版本：2.0（2026-12-02 更新：新增真实中间件全链路门禁、JDK 矩阵、actionlint、本地等价脚本）
- 日期：2026-12-02

> **版本回写（2026-12-13）**：Flink 已升到 **2.2.1 / JDK 17+**，`flink-ci.yml` 的 unit-tests 矩阵只剩
> `jdk 17` 一个任务（JDK 8/11 编不过 `release version 17`），`e2e` 与 `full-link` 也都用 JDK 17。
> 下文 §1.1、§1.2 与 §2 里的「JDK 8/11 双版本」「Kafka 3.7 / ES 8.11」是 1.17.2 时期的历史记录，
> **门禁口径以 workflow 文件为准**；升级清单见 [23-组件升级与造数性能影响](23-组件升级与造数性能影响.md)。

---

## 1. 流水线总览

| 文件 | 触发 | 中间件 | 作用 | 时长量级 |
|---|---|---|---|---|
| `.github/workflows/flink-ci.yml` | push/PR 命中 `car-monit-flink/**`；手动 | JVM 内嵌 Kafka + PG | 构建 + 单测（JDK 8/11）+ 内嵌 e2e + 证据归档 | 3~5 min |
| `.github/workflows/flink-full-link.yml` | 同上；手动（可传 API 地址） | **GitHub service containers**：真实 Kafka 3.7 + PG 15 | 真集群全链路 + 造数 smoke + psql 断言 + 可选接口压测 | 8~12 min |
| `.github/workflows/flink-release.yml` | tag `flink-v*`；手动 | 无 | 产出三个可执行 jar + `deploy/`，可选上传 Release | 2 min |
| `.github/workflows/api-unit-tests.yml` | push/PR 命中 `pro-business-api/**`、`pro-base-common/**`、根 `pom.xml`；手动 | 无 | `mvn -pl pro-business-api -am test`（JDK 8，21 个纯函数用例）+ surefire 报告 | 首次 7 min（冷缓存），缓存命中后 2~4 min |

分工原则：**PR 阶段跑快的（内嵌），合入/夜间跑真的（service containers）**。
两套都跑会导致每个 PR 起两份中间件，浪费 runner 且拉长反馈。

### 1.1 flink-ci

```text
unit-tests (matrix: JDK 8 非 CDC / JDK 11 全量) ─┐
   mvn clean verify                             │ 双版本：现场 JDK 8，容器/开发机多为 11。
   上传 surefire-reports                        │ 只用 source/target=1.8 编译发现不了
                                                │ 「JDK 8 运行时缺 API」的问题。
                                                │ Debezium 2.5 是 Java 11 字节码，
                                                │ JDK 8 用 -pl '!flink-trail-cdc' 排除 CDC 模块。
e2e (JDK 11, needs unit-tests)  ────────────────┘
   mvn package -DskipTests
   java -jar tools.jar e2e --duration=40 --rate=5 --out=target/e2e-ci
   grep -q '"passed":true' target/e2e-ci/verify-report.json   # 门禁
   上传 verify-report.txt/json + trail-map-preview.html
   上传 flink-trail-job-1.0.0.jar（供 full-link 复用）
```

- 内嵌 Kafka 是真实 broker（不是 mock），内嵌 PG 是真实 PostgreSQL 15；
- `set -e` + 非零退出码阻断合并；证据保留 14 天。

### 1.2 flink-full-link

```text
build (JDK 11)
  └── real kafka + postgres e2e
        services: postgres:15 (health: pg_isready)
                  apache/kafka:3.7.0 (KRaft 单节点, heap 768m, health: /dev/tcp 探测)
        java -jar tools.jar e2e-real \
             --init-db=true --kafka-bootstrap=localhost:9092 \
             --jdbc-url=... --duration=45 --rate=8 --parallelism=2 --drain=30
        grep -q '"passed":true'                                     # 门禁
        bulk generation smoke: 200k/表 × 9 表, threads=2
        psql 断言：门架/收费/轨迹三表 count > 0 且 trailpoints 非空
        上传 evidence（报告 + 地图 + 生成日志）
  └── api load test (optional, 仅 workflow_dispatch 且传了 api_base_url)
        ./scripts/api-loadtest.sh --base-url=${{ inputs.api_base_url }} --quick
        上传 loadtest CSV/JSON
```

关键取舍：

- GitHub runner 约 7 GB 内存，Kafka 堆压到 768 MB、PG `shared_buffers` 256 MB，
  **性能数字只用于回归对比，不代表生产容量**（生产容量见 08 报告）；
- `e2e-real` 的 `--init-db=true` 会在容器内建 `jl_data01` schema 与全部分区，无需额外初始化步骤；
- `--drain=30` 让作业在停止生产后再等 30 s 消费完积压，否则末尾轨迹会缺出口点。

### 1.3 flink-release

- 版本 tag 形如 `flink-v1.0.0`；
- 产物：`flink-trail-job`、`flink-trail-simulator`、`flink-trail-tools` 三个可执行 jar + `deploy/`；
- 不推送镜像，避免仓库凭据外泄；镜像由部署流水线另行构建。

---

## 2. 门禁口径

| 门禁 | 判定 | 在哪 |
|---|---|---|
| 编译 | `mvn clean verify` 通过（JDK 11 全量；JDK 8 排除 `flink-trail-cdc`） | flink-ci / full-link |
| 单测 | 车牌、编解码、时间、切分、信封解析、trailtype 策略全绿 | flink-ci / full-link |
| 内嵌端到端 | `verify-report.json.passed == true` | flink-ci |
| 真集群端到端 | 同上，但走真实 Kafka/PG | flink-full-link |
| 契约 | 轨迹点字段齐全、时间单调、坐标完整、速度可达、cid 唯一、编解码可逆 | 两个 e2e |
| 造数可用 | 200k/表 smoke 后三张主表非空、`trailpoints` 非空 | flink-full-link |

端到端校验不是「有数据即通过」，具体口径见 `03-端到端验证报告.md` 第 3 节。

---

## 3. 本地等价命令

```bash
# 等价于 flink-ci 的 build + 单测
mvn -f car-monit-flink/pom.xml -B -ntp clean verify

# 等价于 flink-ci 的 e2e
cd car-monit-flink
java -Dfile.encoding=UTF-8 -Xmx2g -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e --duration=40 --rate=5 --out=target/e2e-ci
grep -q '"passed":true' target/e2e-ci/verify-report.json

# 等价于 flink-full-link（本地用 docker compose 代替 service containers）
./scripts/full-link-test.sh --fresh --duration=45 --rate=8 --parallelism=2

# 一键串起 actionlint → mvn verify → e2e →（可选）全链路 →（可选）压测
./scripts/ci-local.sh --with-full-link

# 只校验 workflow 语法（GitHub 上跑之前先本地过一遍）
actionlint .github/workflows/flink-*.yml
```

`ci-local.sh` 的汇总写到 `car-monit-flink/target/ci-local/summary.txt`，
每一步的原始输出在同目录的子文件里，便于贴到 PR 描述。

---

## 4. 与主仓库流水线的关系

主仓库已有 Java/Go/Python/Rust/C++ 多语言流水线。本模块独立构建，原因：

1. Flink 依赖与 Spring Boot BOM 存在 Jackson/Log4j 版本冲突；
2. 轨迹作业不需要打进 API 的 fat jar；
3. 端到端测试需要内嵌 Kafka/PG，与 API 的单测环境隔离。

因此两个 workflow 都只监听 `car-monit-flink/**`，不影响既有语言流水线。
`concurrency.cancel-in-progress` 保证同一分支连续 push 时只跑最新一次。

---

## 5. 真实运行结果（2026-12-03）

推送 `139ed28f` 后两个工作流自动触发，**全部 success**：

| 工作流 | Job | 耗时 | 结果 |
|---|---|---:|---|
| `flink-ci` | unit tests (jdk 8) | 0.8 min | success |
| `flink-ci` | unit tests (jdk 11) | 0.9 min | success |
| `flink-ci` | embedded kafka + postgres e2e | 1.9 min | success |
| `flink-full-link` | real kafka + postgres e2e | 4.2 min | success |
| `flink-full-link` | api load test (optional) | — | skipped（未传 `api_base_url`，符合设计） |

Run ID：`47025213143`（flink-ci）、`47025213292`（flink-full-link）。

首次运行验证了三件此前只在本地推断的事：

1. **磁盘够用**：内嵌 PG + Kafka 在 `ubuntu-latest` 上未触发空间不足；
2. **artifact 路径正确**：`upload-artifact` 与 `--out` 目录一致，证据文件可下载；
3. **service container 健康检查足够快**：`/dev/tcp` 轮询 Kafka 未超时，`e2e-real` 一次通过。

> 结论：`actionlint` + 本地等价执行 + 真实 run 三者一致，流水线可交付。
> 唯一跳过的是可选压测 job（需要外部 API 地址与 token，属预期行为）。

---

## 5.1 `api-unit-tests` 首次真跑（2026-12-07）

| 项 | 值 |
|---|---|
| Run ID | `47680347029`（commit `9723f2fb`） |
| 结论 | **success** |
| 耗时 | 7 分 20 秒（17:38:32Z → 17:45:52Z）；本地同命令 2 分钟，差异在 Maven 冷缓存 |
| 用例 | 21 个，Failures 0 / Errors 0 |

这一步补上了此前的门禁缺口：根 pom 把 `skipTests` 设为 `true`，`_java.yml` 又显式带
`-DskipTests`，API 单测从未在 CI 执行过；现在由模块级 `skipTests=false` 覆盖，
`mvn -DskipTests package` 仍可跳过（user property 优先），不影响现有打包。

## 6. 后续可增强

- savepoint 升级演练 job（需要长驻 Flink 集群，GitHub 托管 runner 不适合）；
- GaussDB 真实环境 e2e（self-hosted runner，需网络可达）；
- 压测基线趋势入库：把 `ApiLoadTestCli` 的 JSON 与历史对比，回归超过阈值即失败；
- 造数镜像化：把 10M 造数打成 job，避免每次 CI 重跑 40 分钟。
