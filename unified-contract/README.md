# unified-contract · 统一契约运行时

> **状态**：T-01 已实现（JCS / payloadHash / 事件信封校验 / 对拍 CLI，52 个 JUnit 用例）；
> T-00b 已随主工程升到 Java 21（字节码 major 65）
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
自带一个严格 RFC 8259 解析器（`json` 子包）；消费方若已有解析好的结构，
也可以直接构造 `JsonValue` 跳过解析——**不引入三方 JSON 库**。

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
mvn -pl unified-contract test          # 52 个用例（RFC 向量 + 可证伪元测试）
mvn -pl unified-contract -am package   # 与主工程一起构建
```

T-01 已落地的门禁（全部实跑）：

| 门禁 | 位置 | 结果 |
|---|---|---|
| RFC 8785 附录 B 的 20 个 IEEE-754 向量 | `JcsNumberTest` | 20/20 |
| 与 `jcs.py` 对拍 10,000 组随机双精度 + 3,000 组嵌套结构 | `tools/unified-platform/tests/test_contract_parity.py` | 零差异 |
| 16 个负向样本的"收/拒 + 规则码" | `EventValidatorTest` + 对拍测试 | 逐例一致 |
| 故意改坏数字格式必须红 | `GateCanFailTest` | 3 处退化全部被抓 |
| Java 21 字节码（major 65） | `GateCanFailTest` | 通过 |

```bash
mvn -pl unified-contract test
PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 python3 -m pytest \
    tools/unified-platform/tests/test_contract_parity.py -q
```

## 4.1 怎么用

```java
// 1) 算哈希（事件已经是 JsonValue 树）
String hash = PayloadHasher.payloadHash(event);

// 2) 校验信封（注册表由调用方加载）
EventValidator validator = new EventValidator(registry, true);
List<Issue> issues = validator.validate(event);
if (!EventValidator.passed(issues)) {
    // EventValidator.errorCodes(issues) 与 Python 侧码表同名同义
}

// 3) 命令行对拍（NDJSON 进、NDJSON 出）
//    java -cp target/classes com.ruoyi.contract.cli.ParityCli canon
//    java -cp target/classes com.ruoyi.contract.cli.ParityCli hash
//    java -cp target/classes com.ruoyi.contract.cli.ParityCli validate \
//         --registry docs/unified-platform/appendix/D-来源注册表.json
```

**边界**：本模块只做信封规则（S001–S003、E/V/T/H/P）。JSON Schema 结构校验
（S004/S005）由生成出来的 schema 与各语言引擎负责——零依赖装不下 Draft 2020-12，
硬写一个半成品解析器只会制造第二套判定。

## 5. 目录

```text
unified-contract/
├── pom.xml
├── README.md
└── src/
    ├── main/java/com/ruoyi/contract/
    │   ├── package-info.java          # 归属与依赖纪律
    │   ├── ContractModule.java        # 版本自证常量
    │   ├── json/                      # JsonValue + 严格 RFC 8259 解析器
    │   ├── jcs/                       # RFC 8785 规范化（ES 数字格式）
    │   ├── hash/PayloadHasher.java    # sha256:<hex>
    │   ├── validate/                  # 信封校验与规则码
    │   └── cli/ParityCli.java         # 跨语言对拍入口
    └── test/java/com/ruoyi/contract/  # 52 个用例，含可证伪元测试
```
