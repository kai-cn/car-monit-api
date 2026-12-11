# ES9 查询路径修复（补做 §8 遗留项「ES9 查询客户端」）

本轮把 23 号文档 §6.10 定位的「ES 9.5.7 破坏 API 查询路径」从**阻塞项**推进到**已修复并实测**。
结论先行：**不需要整体迁移 30+ 个类到新客户端**；只需把 HLRC 7.17 固化的旧 range 语法
替换为 ES7/8/9 通用的 gte/lte，一处工具类 + 15 处调用点即可，改动 8 个文件。

## 根因（100% 确认，逐字复现）

HLRC `7.17.0` 的 `RangeQueryBuilder.doXContent` 固定把区间序列化为 ES 7.x wire 格式：

```json
{"range":{"snapshottime":{"from":"...","to":"...","include_lower":true,"include_upper":true,"format":"...","boost":1.0}}}
```

用 `HlrcDslDump.java` 抓到的原始输出见 `hlrc-7.17-original-dsl.txt`。
`dsl-compat-probe.sh` 对真实 ES9.5.7 实测：

| 请求体 | 结果 |
|---|---|
| HLRC 原样（from/to/include_*） | ❌ `[bool] failed to parse field [filter]`，caused by `[range] query does not support [from]` |
| 仅把 from/to → gte/lte | ✅ 200 |
| wildcard 的 `{"wildcard":"..."}` 老写法 | ✅ ES9 仍接受（非阻塞点） |

错误文本与 API e2e 日志 `api-es9.log` 中的 `[bool] failed to parse field [filter]` 逐字一致，
列号差异仅因索引/字段名长度不同。手工 curl 等价 DSL（gte/lte）在 ES9 正常（11 hits），
确认是客户端序列化格式问题，不是数据/索引问题。

## 修复

新增 `pro-business-api/src/main/java/com/ruoyi/mq/config/Es9RangeQueryBuilder.java`：
继承 `RangeQueryBuilder`（完整保留 gte/lte/gt/lt/from/to/format/timeZone 等 API），
仅重写 `doXContent` 输出 `gte/lte`，并显式写出 `range` 包裹层。
8 个类的 15 处 `QueryBuilders.rangeQuery(...)` 全部替换为 `Es9RangeQueryBuilder.range(...)`。
gte/lte 在 ES7/8/9 均合法，因此对旧集群向后兼容。

> 曾尝试「在 RestClient 上注册 HttpRequestInterceptor 改写请求体」：单测能改写 entity，
> 但 async client 实际发送的是拦截前已捕获的旧字节，端到端仍报 from 不支持——已放弃该方案，
> 源码中不保留。这是本轮如实记录的一次失败尝试，原始诊断证据已补齐：
> `interceptor-failed-e2e.log`（`IC body` 显示改写成功为 gte/lte，但 ES9 仍回 `[range] does not support [from]`，
> 证明 async client 发送旧字节）、`interceptor-search-fail2.log`/`interceptor-search-fail3.log`
> （缺 hppc 依赖与改写不生效的排查）、`hlrc-index-npe.log`（HLRC 7.17 index 到 ES9 的响应体 NPE，
> 另一处不兼容）、`es9-dsl-probe.sh`（候选 DSL 探测）、以及诊断源码
> `Es9InterceptorE2E.java`/`Es9Diag.java`/`Diag.java`。最终采用源头生成 gte/lte 的方案。

## 验证

1. **单测**（`Es9RangeQueryBuilderTest`，3 用例全绿）：输出含 gte/lte、无 from/to/include_*、
   在 bool.filter 中组合正常。
2. **端到端 HLRC→ES9**（`Es9RangeE2E.java`）：用真实 HLRC 7.17 客户端 +
   `Es9RangeQueryBuilder` 连 ES9.5.7，查询返回 `hits=1`（`range-builder-e2e.log`）。
3. **真实 API + ES9**（`api-verify.sh` / `api-es9-verify-output.txt`）：Java 8 启动修复后 jar，
   `ELASTICSEARCH_PORT=9209`、`TRAFFIC_QUERY_ENGINE=es`：

   | 接口 | 修复前（旧 jar） | 修复后 |
   |---|---|---|
   | `/base/snapshotflow/list`（精确车牌） | 503 `x_content_parse_exception [bool] filter` | `code:200 查询成功` |
   | `/base/sysutil/carTrackQueryByCarNo` | 503 parse 失败 | `code:200`，返回 2 条真实轨迹 |
   | `/api/v1/large/carTrackQueryByCarNo` | 503 parse 失败 | `code:200` |
   | `/api/v1/large/stats/group` | 500 parse 失败 | 500 `index_not_found [snapshot_flow]`（既有 bug，见 README 上层记录，与 ES9 无关） |

   > 验证用 ES9 容器 `cmt-es9-test`（9209），2g 堆 + 4g 容器上限，稳定运行；
   > 佐证 §6.10 的 OOM 是 1g 容器上限过低，而非需换更大机器。
   > `/base/*` 首轮曾 500，根因是 Redis 未启动（`RedisConnectionFailureException`），
   > 启动 `cmt-redis` 后恢复正常，与 ES DSL 无关。
   > `api-es9fix-full.log` 是本次验证的**完整原始日志**（4112 行，含调试全过程）；
   > 其中 20:56~20:57 的 `[统一查询] 查询失败 ds=TRAIL 降级 MySQL` 出现在 Redis 未就绪/
   > ES9 容器无 trail 索引阶段，属过程记录，不代表修复失败——最终结果以
   > `api-es9-verify-output.txt`（Redis 就绪后重跑）为准。保留完整日志以如实呈现试错轨迹。

## 复现

```bash
# 1) 起 ES9（充足内存）
docker run -d --name cmt-es9-test -p 9209:9200 \
  -e discovery.type=single-node -e xpack.security.enabled=false \
  -e "ES_JAVA_OPTS=-Xms2g -Xmx2g" --memory=4g docker.1ms.run/library/elasticsearch:9.5.7
# 2) 抓 HLRC 7.17 原始 DSL 并对 ES9 探测（见 HlrcDslDump / dsl-compat-probe.sh）
# 3) 起 PG19(5433)/Redis(6379) + Java8 启动修复后 jar，跑 api-verify.sh
```
