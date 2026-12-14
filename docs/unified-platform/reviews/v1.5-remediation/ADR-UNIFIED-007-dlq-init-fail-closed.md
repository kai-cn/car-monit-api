# ADR-UNIFIED-007：配置 Kafka DLQ 后初始化失败必须拒绝启动，不得回退本地文件

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：归档消费者 DLQ 启动配置
- 影响级别：P0 数据完整性

## 背景与根因

ADR-UNIFIED-001 已将 DLQ 写入失败改为 fail-closed，但复核启动路径时发现：`from_env()` 对 Kafka Producer 初始化异常仍只记日志并继续。如果同时配置 `LAKEHOUSE_DLQ_PATH` 和 `LAKEHOUSE_DLQ_TOPIC`，Kafka 初始化失败后仍会返回 JSONL Sink，消费者可能在本地文件成功写入后提交 Kafka 源位点。

多实例/容器生产环境的本地文件不是可靠的权威死信存储，可能随 Pod 重建丢失，不能替代 Kafka DLQ。

## 决策

1. 一旦配置 `LAKEHOUSE_DLQ_TOPIC`，Kafka Producer 初始化失败必须终止启动。
2. 不允许在 Kafka DLQ 初始化失败时退化为 JSONL 或 NullDeadLetter。
3. JSONL 仅在未配置 Kafka topic 的本地/测试模式使用；生产配置已强制要求 topic。
4. 运行期投递失败仍按 ADR-UNIFIED-001 阻止源位点提交。

## 验证

新增测试模拟 Kafka Producer 构造失败，同时配置文件路径和 Kafka topic，必须抛出 RuntimeError，禁止回退到文件 Sink。
