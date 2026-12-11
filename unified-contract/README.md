# unified-contract · 统一契约运行时

> **状态**：T-00 骨架（构建接线完成，实现待 T-01）；T-00b 已随主工程升到 Java 21
> **归属**：A-契约（见 [`docs/unified-platform/write-domains.md`](../docs/unified-platform/write-domains.md)）
> **消费方**：`pro-business-api`（Boot 4.1.2 / Java 21）、`car-monit-flink`（Java 21）

## 1. 这个模块解决什么问题

`payloadHash` 同时用于三处：

| 用途 | 位置 |
|---|---|
| Kafka↔Bronze 对账 | `tools/unified-platform/reconcile_bronze.py` |
| ES `REBUILD` 抽样核验 | `tools/unified-platform/es_cutover.py` |
| 事件校验 `H002` | `tools/unified-platform/validate_events.py` |

三处必须算出**同一个值**。权威实现是 Python 的 `tools/unified-platform/jcs.py`（RFC 8785，键按 UTF-16 code unit 排序，数字按 ECMAScript `Number::toString`）。

Java 侧如果没有同一份实现，就会出现：Java 校验通过、Flink 算出不同哈希、对账天天报差异，而差异原因藏在浮点格式化里，极难定位。

## 2. 为什么是 Java 21 字节码、零依赖

| 消费方 | 运行时 | 约束 |
|---|---|---|
| `pro-business-api` | Spring Boot 4.1.2 / JDK 21 | 根 POM `maven.compiler.release=21`（T-00b） |
| `car-monit-flink` | Flink 2.2.1 / JDK 21 | 与主工程工具链已统一 |

> **历史**：T-00 时主工程还在 Boot 2.7 / JDK 8，当时取 Java 8 字节码（major 52）作最低公共分母。
> T-00b 完成 Boot 4.1.2 / JDK 21 移植后（ADR-062 修订），两个消费方运行时均为 JDK 21，
> 字节码随之抬到 **Java 21（major 65）**。Flink 集群部署侧需同步使用 JDK 21 运行时。

**零依赖纪律（硬性，不随字节码版本变化）**：不得引入 Spring、Jackson、Flink、Guava、commons-lang3 或任何三方库。
需要 JSON 解析时由调用方传入已解析结构或原始字符串——选型权留给消费方。

## 3. 怎么被消费

`unified-contract` 是**根 reactor 的模块**（`pro-api` 聚合），不是 Flink reactor 的模块。
Flink 侧跨 reactor 引用，构建顺序要求：

```bash
# 1) 先装契约 jar 到本地仓库
mvn -q -pl unified-contract -am install -DskipTests

# 2) 再构建 Flink（T-05 会在 flink-trail-archive 里声明依赖）
mvn -f car-monit-flink/pom.xml -DskipTests package
```

> **T-00 阶段刻意未在 `flink-trail-archive` 里声明该依赖**，原因见 ADR-062：
> 一旦声明，`mvn -f car-monit-flink/pom.xml` 就不再能独立构建，而现有 CI
> （`.github/workflows/flink-ci.yml`）正是这么构建的。接线由 T-05 连同 CI 顺序调整一起做。

## 4. 验证

```bash
mvn -pl unified-contract test          # 骨架冒烟（3 个用例）
mvn -pl unified-contract -am package   # 与主工程一起构建
```

T-01 完成后，本模块的测试必须包含：

1. RFC 8785 附录 B 的 20 个 IEEE-754 向量全过
2. 与 `jcs.py` 对拍 10,000 组随机双精度 + 3,000 组嵌套结构，**零差异**
3. 16 个负向样本，每个断言具体规则码（`E002/E003/E006/E007/V001/V002/T006/H002`…）
4. **故意改坏一个数字格式 → 测试必须红**（只测通过的门禁等于没有门禁）

## 5. 目录

```text
unified-contract/
├── pom.xml
├── README.md
└── src/
    ├── main/java/com/ruoyi/contract/
    │   ├── package-info.java      # 归属与依赖纪律
    │   └── ContractModule.java    # 版本自证常量
    └── test/java/com/ruoyi/contract/
        └── ContractModuleTest.java
```
