# ADR-UNIFIED-003：无 Bronze 行的 DLQ 批次仍须确认源位点

- 状态：Accepted（代码与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：`car-monit-lakehouse` 归档消费者
- 影响级别：P0 消费活性与死信完整性

## 背景与根因

原 `IngestPipeline.flush()` 在 `self.buffer` 为空时立即返回。若一个 Kafka poll 批次全部是契约/DQ 拒绝事件：

1. 每条事件同步写入 DLQ；
2. `_ingest()` 更新 `pending_offsets`；
3. 由于没有正常 Bronze 行，`flush()` 提前返回，不提交 Kafka 位点。

因此纯坏消息批次会在消费者重启/重新分配后反复消费。该问题与 DLQ 持久化失败不同：此处 DLQ 已成功，但消费确认没有发生。

## 决策

1. flush 的触发条件从“存在 Bronze 缓冲行”改为“存在 Bronze 缓冲行或待提交位点”。
2. 有 Bronze 行时，必须先完成 Iceberg 写入，再提交 Kafka 位点。
3. 没有 Bronze 行但存在待提交位点时，表示这些消息已由同步 DLQ Sink 持久化；此时允许直接提交位点。
4. Kafka 位点提交成功后清理 `pending_offsets`；失败时保留，供后续重试。
5. 生产环境必须配置 Kafka DLQ Topic；本地文件 DLQ 仅用于开发/测试，不能作为多实例生产环境的权威死信存储。

## 验证

新增回归测试：单批仅含非法 JSON，断言：
- DLQ 恰好收到一条记录；
- Bronze 行数为零；
- Kafka next-offset 被提交到 10。

生产配置校验增加 `LAKEHOUSE_DLQ_TOPIC` 强制要求。

## 语义边界

DLQ Sink 的持久化成功必须先于源位点提交。Kafka DLQ 的 broker delivery ACK 由 ADR-UNIFIED-001 定义。若 Kafka DLQ 写入失败，当前消息位点不得推进。
