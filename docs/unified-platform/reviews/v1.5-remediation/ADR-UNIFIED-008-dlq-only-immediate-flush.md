# ADR-UNIFIED-008：纯 DLQ 批次必须在当前 poll 后立即触发位点提交

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：`IngestPipeline` poll/flush 调度
- 影响级别：P0 消费活性

## 背景与根因

ADR-UNIFIED-003 修复了 `flush()` 在 Bronze 缓冲为空时直接返回的问题，但进一步检查调度条件发现：`_due_for_flush()` 原先只检查 Bronze buffer，且 `_ingest()` 只在正常行达到 flush_rows 时主动 flush。纯坏消息 poll 虽然已经进入 DLQ 并积累 pending_offsets，仍不会及时调用 flush；持续有消息时，可能长期不提交这些位点。

## 决策

1. `_ingest()` 在一个 poll 批次没有 Bronze 行但存在 pending_offsets 时立即调用 flush。
2. `_due_for_flush()` 同时考虑 pending_offsets，使位点提交失败后可以在 flush interval 到期时重试。
3. 成功提交 Kafka 位点后更新 flush 时间并清空 pending_offsets；提交失败时保留位点供后续重试。

## 验证

新增测试直接调用一次 `_ingest()`，在不等待 idle timeout、不依赖进程退出的情况下，断言 DLQ 写入后 Kafka next-offset 已提交。
