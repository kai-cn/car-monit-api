# ADR-UNIFIED-001：DLQ 持久化失败必须阻止源位点提交

- 状态：Accepted（实现已提交，等待 CI 与集成环境验证）
- 日期：2026-12-14
- 范围：`car-monit-lakehouse` Kafka → Bronze 归档链路
- 影响级别：P0 数据完整性

## 背景与证据

原实现存在三条可复现的失败路径：

1. `MultiDeadLetter.write()` 捕获 Sink 异常后仅记录日志并返回。
2. `KafkaDeadLetter.write()` 仅调用 `produce()` 与 `poll(0)`；这只能表示消息进入本地生产者队列，不能证明 broker 已确认。
3. `from_env()` 在没有 DLQ 目的地或 Kafka DLQ 初始化失败时退化为仅日志。

采集管道在 `IngestPipeline._handle()` 中拒绝坏消息后会继续处理，随后 `_ingest()` 推进批次位点。因此 DLQ 不可用时，源位点仍可能前进，导致事件既未进入 Bronze，也未可靠进入 DLQ，形成不可恢复的数据缺口。

## 决策

1. DLQ 写入采用 fail-closed 语义：任一已配置 Sink 写入失败，必须向上抛出异常。
2. Kafka DLQ 在返回成功前等待投递完成；超时或 delivery callback 报错均视为失败。
3. DLQ 未配置任何可靠目的地时，启动构建失败，不再静默退化为 NullDeadLetter。
4. DLQ Sink 关闭失败也必须暴露给进程/编排层，不能静默吞掉。
5. 对多 Sink fan-out，不承诺跨系统原子性。前序 Sink 可能已成功而后序 Sink 失败，因此下游必须按 `(topic, partition, offset)` 幂等去重；生产推荐优先使用单一 Kafka DLQ 作为权威死信目的地。

## 运行语义

- 好消息：写 Bronze 成功后提交对应 Kafka next-offset。
- 坏消息：只有 DLQ 已确认持久化后，才允许推进对应源位点。
- DLQ 失败：当前消费循环失败退出；该消息位点不提交，由编排重启后重放。
- Bronze 写失败：沿用既有语义，不提交源位点。

## 验证

新增回归测试覆盖：
- DLQ 写失败时源位点不提交。
- MultiDeadLetter 任一 Sink 失败向上传播。
- 未配置 DLQ 目的地时拒绝构建。

Kafka broker ACK / delivery timeout 需要在集成环境通过真实 Kafka 故障注入验证；单元测试不等价于 broker 级证明。

## 兼容性与迁移

部署前必须为每个 ingest 实例配置：
- 生产：`LAKEHOUSE_DLQ_TOPIC` 指向具备 ACL、保留策略和监控的 DLQ topic；
- 本地/离线：`LAKEHOUSE_DLQ_PATH` 指向持久化目录。

不能只配置日志。DLQ topic 应设置足够保留期、独立消费告警、按源坐标幂等重放能力。
