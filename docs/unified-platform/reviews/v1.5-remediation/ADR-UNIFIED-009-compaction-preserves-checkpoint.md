# ADR-UNIFIED-009：Bronze compaction 必须继承 Kafka checkpoint

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：Bronze Iceberg snapshot maintenance
- 影响级别：P1 灾备恢复与数据完整性

## 背景与根因

Kafka next-offset 与 batch_id 存在 Iceberg snapshot summary 中，写入与数据原子提交。消费者启动时只从最近 50 个快照恢复位点。Bronze compaction 使用 `table.overwrite()` 创建新快照，但原实现只写 `lakehouse.maintenance` 和 `lakehouse.day` 属性，没有继承 Kafka offset summary。

当 compaction 快照成为当前快照后，原 ingest snapshot 可能在 30 天后被 `expire_snapshots` 清理。此时最新快照没有 Kafka checkpoint，重启恢复会返回空位点；Kafka group offset 被重置或灾备重建时可能从错误位置开始，无法证明数据完整性。

## 决策

1. Bronze compaction 创建快照时，必须复制最近的 `lakehouse.kafka.offsets`、`lakehouse.batch_id`、行数与重复数摘要。
2. 维护快照因此成为新的 checkpoint-bearing snapshot，后续 snapshot expiration 可以保留当前恢复锚点。
3. 不改变 Bronze 数据的 SoR 角色；compaction 只改变文件布局，不得改变消费位点语义。
4. 新增任何会创建 Bronze snapshot 的维护操作，都必须审查并继承 checkpoint 元数据。

## 验证

新增回归测试：写入 3 个带 Kafka offset 的批次，执行独占分区 compaction，断言 compaction 后 `offsets_from_table()` 与 `latest_batch()` 仍返回原 checkpoint 和 batch_id。
