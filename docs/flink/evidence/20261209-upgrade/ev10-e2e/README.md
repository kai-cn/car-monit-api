# EV-10：两个 e2e job 从红转绿（依赖对齐）

22 号文档 §7.5 登记 EV-10 阻塞 e2e 门禁。本轮（23 号升级轮）修复依赖层不兼容，实测两条 e2e 均可运行。

## 修复内容

| 问题 | 根因 | 处置 |
|---|---|---|
| 内嵌 e2e `NoClassDefFoundError: ControlledShutdownRequest$Builder` | `spring-kafka-test 2.9.13` 起 ZK 模式 broker（kafka 3.2.3），Kafka 4.x 已删该类 | 升 `spring-kafka-test 4.2.0`（broker kafka 4.4.0），`EmbeddedKafka` 改用 `EmbeddedKafkaKraftBroker`（KRaft，无 ZK） |
| `NoSuchMethodError: Utils.mkSet` / `Utils.registerMBean` | kafka-clients 版本被钉在 4.2.0，与 broker 4.4.0 API 不符；且 shade 缓存污染导致旧 `Utils` 抢占 | 父 pom `kafka.version` 升到 4.4.0（三处统一：Flink connector 传递、spring-kafka-test broker、Docker broker）；`mvn clean package`（必须 clean，否则 shade 复用旧类） |
| `junit-platform CollectionUtils.forEachInReverseOrder` | spring-kafka-test 4.x 以 compile 作用域传递 junit 6.1.3，覆盖父 pom 的 5.9.3 | 在 spring-kafka-test 依赖上排除 junit-jupiter-api / junit-platform-* 四个传递依赖，由父 pom 统一仲裁到 5.9.3 |
| e2e-real `NoClassDefFoundError: RecordEmitter` | connector-kafka 4.x 把 FLIP-27 公共类标 provided，shaded tools jar 未带 | 父 pom + tools pom 显式加 `flink-connector-base 2.2.1` |
| e2e-real checkpoint state 超内存上限 | RealE2ECli 的 `jobArgs` 未透传 `checkpoint.dir`，hashmap backend 超过 5 MiB | `jobArgs` 透传 `checkpoint.dir` / `state.backend`，运行期用文件系统 checkpoint storage |

## 实测结果

| 场景 | 修复前 | 修复后 |
|---|---|---|
| 内嵌 e2e（`e2e`） | `ControlledShutdownRequest$Builder` NoClassDefFound | **`passed=true`**，全部 12 项检查通过 |
| e2e-real（`e2e-real`，真 Kafka 4.4 + PG19） | `RecordEmitter` NoClassDefFound | 链路完整跑通；checkpoint 溢出消失；仅 EV-07 两项（经纬度/速度）失败 |
| 全模块单测 | 176 全绿 | 176 全绿（版本调整后仍全绿） |

> e2e-real 的 `passed=false` 只剩「轨迹点具备经纬度 / 相邻点速度物理可达」两项，
> 这是 22 号文档 §7.2 已登记的 **EV-07**（模拟器跨设施点对时序不可达），**不属于 EV-10**，
> 本轮不修。所有 EV-10 相关的类加载 / API / checkpoint 错误均已消除。

## 证据文件

- `embedded-before.log` / `real-before.log`：修复前复现的两类 NoClassDefFound
- `embedded-after.log` / `real-after.log`：修复后运行日志
- `embedded/verify-report.json`：`passed=true`
- `real/verify-report.json`：仅 EV-07 两项失败
- `build-and-test.log`：`mvn clean package` 全绿 + 176 单测

## 复现

```bash
cd car-monit-flink
mvn -q clean package                          # 必须 clean
java -Xmx2048m -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e --duration=40 --rate=5 --out=target/e2e
# 真中间件路线需 Kafka + PG：
java -Xmx1536m -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e-real --kafka-bootstrap=127.0.0.1:9092 \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5433/routechk2?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb --init-db=false \
  --checkpoint-dir=file:///tmp/e2ecp --out=target/e2e-real
```
