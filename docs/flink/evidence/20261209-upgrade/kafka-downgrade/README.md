# Kafka 4.4 降级路径实测（§6.2 补证）

结论：**KRaft 元数据从 4.4-IV2 降到 3.7-IV2 或 4.0-IV3 均被 broker 明确拒绝**；
用 3.7 broker 直接挂载 4.4 数据卷也无法启动。升级 4.4 前须按「重建集群 / 逻辑迁移」预案。

## 1. 官方 downgrade 被拒（硬证据）

```
$ kafka-features.sh downgrade --metadata 3.7-IV2
Unsupported metadata.version downgrade from 33 to 17. Refusing ... might delete metadata information.
$ kafka-features.sh downgrade --metadata 4.0-IV3
Unsupported metadata.version downgrade from 33 to 25. Refusing ...
```

先降依赖特性 `group.version=0`、`transaction.version=0` 后再试，元数据降级仍被拒（`downgrade-refusal.txt`）。
`metadata.version` 当前 4.4-IV2（level 33），SupportedMinVersion=3.3-IV3 只是「能识别」，不代表「可降级到」。

## 2. 3.7 broker 挂载 4.4 卷启动失败（旁证，注意归因）

`kafka37-boot-failure.log` 中 3.7 broker 抛 `Invalid cluster.id in meta.properties`，
直接原因是启动参数带了默认 `CLUSTER_ID`，与卷内 meta.properties 记录的 cluster.id 不一致。
**该日志证明的是 cluster.id 校验失败，不是纯粹的版本不兼容**——归因需谨慎。
降级不可行的硬证据以第 1 节官方拒绝为准；卷格式不兼容作为补充观察，不作为独立结论。

## 3. 数据完好性复核

3.7 启动失败后恢复 4.4 broker，`downgrade-probe` topic 的 100 条消息仍可消费，
证明失败尝试未破坏卷数据（`features-before.txt` 记录尝试前的特性集）。

## 复现

```bash
docker exec cmt-kafka /opt/kafka/bin/kafka-features.sh --bootstrap-server localhost:29092 describe
docker exec cmt-kafka /opt/kafka/bin/kafka-features.sh --bootstrap-server localhost:29092 downgrade --metadata 3.7-IV2
```
