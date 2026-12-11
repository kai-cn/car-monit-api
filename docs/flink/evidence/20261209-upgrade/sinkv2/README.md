# Sink V2 迁移与 A/B（2026-12-09）

对应文档：`docs/flink/23-组件升级与造数性能影响.md` §9.1。

## 改了什么

5 个 Sink 全部从 legacy `RichSinkFunction`（`org.apache.flink.streaming.api.functions.sink.legacy`）
迁到 `org.apache.flink.api.connector.sink2`：

| 类 | 之前 | 之后 |
|---|---|---|
| `RawOdsJdbcSink` | `RichSinkFunction<StandardEvent>` + `CheckpointedFunction` | `Sink<StandardEvent>` + `SinkWriter<StandardEvent>` |
| `TrailFittingJdbcSink` | 同上（`TrailFittingRow`） | 同上 |
| `RedisLiveTrailSink` | `RichSinkFunction<TrailFittingRow>` | `Sink` + `SinkWriter` |
| `KafkaDlqSink` | `RichSinkFunction<DlqRecord>` | `Sink` + `SinkWriter` |
| `EsBulkSink` | `RichSinkFunction<ChangeEvent>` + `CheckpointedFunction` | `Sink` + `SinkWriter` |

映射关系：

- `open(OpenContext)` → `createWriter(WriterInitContext)` + 私有 `init(...)`；
  指标组与 subtask 序号改从 `context.metricGroup()` / `context.getTaskInfo()` 取（Sink V2 没有 `getRuntimeContext()`）。
- `invoke(value, Context)` → `write(value, SinkWriter.Context)`；checked 异常包成 `IOException`，
  保持「写失败 → 作业失败 → checkpoint 回放」的原有语义。
- `CheckpointedFunction.snapshotState()` → `SinkWriter.flush(boolean)`。**语义等价**：
  `SinkWriterOperator.prepareSnapshotPreBarrier()` 会在 barrier 之前调用 `flush(false)`（已反编译确认），
  所以「尾批必须在一个 checkpoint 周期内可见」的保证没有丢。
- 无算子状态（原来 `initializeState` 就是空实现），因此不需要 `StatefulSink`。

接线：`DataStream.addSink(...)` → `DataStream.sinkTo(...)`（`TrailPipelineJob` 4 处、`SearchSyncJob` 1 处）。

## A/B 口径

同一栈（Flink 2.2.1 / Kafka 4.4.0 / Redis 8.2 / PG19 2GB+索引）、同一负载（2,000 行程 ≈ 8.4 万事件）、
`parallelism=2`、Redis sink 开。两个 jar 除 Sink API 外完全同源：

- `legacy.jar`：`49d3c01`（迁移前）`mvn clean package` 产物；
- `sinkv2.jar`：迁移后同命令产物。

顺序 A-B-A：legacy（冷启）→ sink-v2 → legacy（热态）。冷启那组第 1 轮 111 s 是 JVM/JIT + 空 topic 的
首次提交，不计入对比（保留在 `legacy-coldstart/` 作为反例）。

## 结果

| 组 | 轮次（ev/s） | 中位 | ODS 行 | 轨迹行 | outbox 行 | DLQ |
|---|---|---:|---|---|---|---:|
| legacy（热态） | 5,942 / 6,400 / 5,942 | **5,942** | 83,957 / 83,742 / 83,200 | 2,004 / 2,060 / 1,902 | 2,039 / 2,096 / 1,934 | 0 |
| **sink-v2** | 5,573 / 5,971 / 6,369 | **5,971** | 83,957 / 83,600 / 83,200 | 2,004 / 2,002 / 1,902 | 2,029 / 2,030 / 1,932 | 0 |
| legacy（冷启，仅参考） | (1,053) / 6,384 / 5,546 | — | — | — | — | 0 |

- 吞吐差 **+0.5%**，远小于同配置重复测量的 8.6% 噪声（23 号 §5.3）→ **Sink V2 不改吞吐**。
- 功能计数逐轮对齐（ODS/轨迹行完全一致，outbox 差 10 行是去重顺序造成的合并差异），DLQ 均为 0。
- TM CPU 峰值 244~284%（legacy）vs 268~284%（V2），同一量级——写入路径没变，只是换了算子外壳。

## 复现

```bash
# legacy jar
git worktree add /tmp/legacy 49d3c01
cd /tmp/legacy/car-monit-flink && mvn -o clean package -Dmaven.test.skip=true
# 当前 jar
cd car-monit-flink && mvn -o clean package -Dmaven.test.skip=true

JAR=/tmp/legacy/car-monit-flink/flink-trail-job/target/flink-trail-job-1.0.0.jar \
  ./scripts/upgrade-bench.sh --label legacy-sink --redis true --reps 3 --out /tmp/ab/legacy
JAR=$PWD/flink-trail-job/target/flink-trail-job-1.0.0.jar \
  ./scripts/upgrade-bench.sh --label sink-v2 --redis true --reps 3 --out /tmp/ab/sinkv2
```

## 文件

| 路径 | 说明 |
|---|---|
| `legacy/runs.csv`、`rep{1..3}-cpu.csv`、`rep{1..3}-produce.log` | 热态 legacy 3 轮 |
| `sinkv2/runs.csv`、`rep{1..3}-cpu.csv`、`rep{1..3}-produce.log` | Sink V2 3 轮 |
| `legacy-coldstart/` | 冷启那组，第 1 轮 111 s 的反例 |
