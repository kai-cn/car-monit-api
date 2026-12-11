# flink-trail-archive · Bronze 归档作业

> **状态**：T-00 骨架（构建接线完成，实现待 T-05）
> **归属**：A-流（见 [`docs/unified-platform/write-domains.md`](../../docs/unified-platform/write-domains.md)）
> **对拍基准**：[`car-monit-lakehouse`](../../car-monit-lakehouse/README.md)（Python/PyIceberg，156 用例）

## 1. 为什么要有两个实现

| 实现 | 语言 | 吞吐 | 角色 |
|---|---|---|---|
| `car-monit-lakehouse` | Python + PyIceberg | 单进程 ~7k 条/s | **语义基准**：把契约、PII、位点、去重跑通并留证 |
| `flink-trail-archive` | Flink 2.2.1 | 目标 5 万条/s | **生产归档**：扛峰值 |

两者写**同一张 Iceberg 表、同一套快照位点语义**。切换作业不改表、不改下游。

这不是重复建设，是刻意的"慢实现验证语义、快实现承担吞吐"。代价是必须做**同表对拍**，否则两套实现迟早漂移。

## 2. 四条不可协商的语义

1. **append-only，每次投递一行**——同事件投两次就是两行，用 `is_duplicate`/`duplicate_of` 标记，不做 upsert
2. **`ingest_id = topic:partition:offset` 字符串**——不是 64 位哈希（90 亿行/年碰撞期望 2.2 次，会静默丢数，ADR-054）
3. **位点绑 Iceberg 快照**——不拿 Kafka consumer group offset 当真相源
4. **禁止从 `ods_raw_event_archive` 回填**——它丢 UPDATE/DELETE、无版本、明文车牌、无分区（ADR-006）

## 3. 构建

本模块是 Flink reactor 的成员，可独立构建：

```bash
mvn -f car-monit-flink/pom.xml -pl flink-trail-archive -am test
```

**T-00 刻意未声明 `com.ruoyi:unified-contract` 依赖**。原因：它属于根 reactor，
一旦声明，`mvn -f car-monit-flink/pom.xml` 就不能独立构建，而
`.github/workflows/flink-ci.yml` 正是这么构建的（`modules: ""` 构建全部模块）。

接线由 T-05 连同 CI 顺序一起做，两种可选路径见 ADR-062：

| 方案 | 做法 | 代价 |
|---|---|---|
| A（推荐） | 根 reactor 先 `mvn install`，本模块正常声明依赖 | CI 需增加一步，Flink 不再完全独立 |
| B | `build-helper` 把契约源码目录并入本模块编译 | 无需 install，但 IDE 与构建配置变脏 |

无论哪种，**都不允许在本模块里另写一份 JCS**——那正是三方对拍门禁（T-12）要拦的事。

## 4. T-05 需要补的东西

| 项 | 说明 |
|---|---|
| Source | `flink-connector-kafka`，版本按 Flink 2.2 实测锁定（父 POM 已钉 `5.1.0-2.2`） |
| 契约校验 | 用 `unified-contract` 的校验器，错误码与 `validate_events.py` 逐码一致 |
| PII | `plateToken = HMAC-SHA256(KMS keyVersion, plateGroupKey)`；payload AES-GCM |
| Sink | Iceberg（`flink-iceberg` 或自研 writer，需与基座同表语义） |
| 位点 | 快照属性写 offset，支持从快照恢复 |
| 对拍 | 与 `car-monit-lakehouse` 跑同一批 2 万条，比对表内容与快照 offset |
| 压测 | 2 万条/s 无 DLQ；900KB 毒丸只进 DLQ 不拖垮 checkpoint |

## 5. 目录

```text
flink-trail-archive/
├── pom.xml
├── README.md
└── src/
    ├── main/java/com/ruoyi/flink/archive/
    │   ├── package-info.java     # 四条语义 + PII 约束
    │   └── ArchiveModule.java    # archive_source 枚举与版本自证
    └── test/java/com/ruoyi/flink/archive/
        └── ArchiveModuleTest.java
```
