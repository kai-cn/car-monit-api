# Flink RedisLiveTrailSink 真实 Redis 8.2 冒烟（CAS）

> @description: 记录 RedisLiveTrailSink 由 Jedis 改写为 Lettuce 后，对 WSL redis-single（Redis 8.2）执行真实 CAS 写入冒烟的结果与覆盖场景。
> @author: deepseek-v4.1-flash
> @date: 2026-12-16 17:30:00
> @usage: 先确保 WSL Redis 8.2 监听 127.0.0.1:6379，再执行下方 Maven 命令开启 -Dredis.live=true。
> @dependencies: car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/RedisLiveTrailSink.java、lettuce-core 7.5.2.RELEASE、WSL redis-single 8.2

## 1. 用例与场景

新增 `flink-trail-job/src/test/java/com/ruoyi/flink/job/sink/RedisLiveTrailSinkLiveIT.java`，
默认跳过（`@EnabledIfSystemProperty(named = "redis.live", matches = "true")`），只在真实 Redis 上运行：

- 通过 Lettuce `RedisClient` 直连 `127.0.0.1:6379`，清理测试 key；
- 用 Flink Sink V2 `createWriter(WriterInitContext)` 构造真实 `RedisLiveTrailSink`（`WriterInitContext` /
  `SinkWriterMetricGroup` / `Counter` 用 JDK 动态代理提供最小实现，从而校验 `written/rejected` 指标计数）；
- 写入轨迹 `TrailFittingRow`（3 个轨迹点 → `version=3`），验证：
  1. 首次写入成功，key 存在且 `version=3`，TTL 在 `(0, 120]` 秒，活跃指针 `trail:live:plate:<plate>:active` 指向该 key；
  2. 补点重放旧版本（2 个点 → `version=2`）被 CAS Lua 拒绝：原值仍 `version=3`，`written=1`、`rejected=1`；
  3. 新版本（4 个点 → `version=4`）覆盖成功：`version=4`，`written=2`、`rejected=1`，活跃指针不变；
  4. 结束后删除测试 key（无残留）。

## 2. 执行结果

环境：WSL `redis-single`，镜像 `redis:8.2`，`redis-cli ping` → `PONG`。

```bash
cd /d/work/IdeaProjects/car-monit-api/car-monit-flink
mvn -o -pl flink-trail-job -am test \
  -Dtest=RedisLiveTrailSinkLiveIT -Dredis.live=true \
  -Dsurefire.failIfNoSpecifiedTests=false
```

结果：**BUILD SUCCESS / Tests run: 1, Failures: 0, Errors: 0, Skipped: 0**。
测试输出：`[RedisLiveTrailSinkLiveIT] PASS: 首写/旧版拒绝/新版覆盖/TTL 全链路通过`。

## 3. 备注

- 此前 `sinkv2/README.md` 仅完成 Lettuce 编译验证，本用例补齐真实 Redis 8.2 的 CAS Lua 写入验证。
- 验证结束后执行 `redis-cli keys "trail:live:*"` 为空。
