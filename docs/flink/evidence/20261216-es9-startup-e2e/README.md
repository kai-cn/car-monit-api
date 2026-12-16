# ES 9.5.7 启动级端到端实测（9902 pro-business-api）

> @description: 记录 2026-12-16 在 Windows 本机启动 pro-business-api（9902）连接 WSL ES 9.5.7 / PG18 / Redis 8.2 / Kafka 4.4.0 的完整链路实测结果、发现的缺陷与修复。
> @author: deepseek-v4.1-flash
> @date: 2026-12-16 17:30:00
> @usage: 复现步骤与命令见本文“复现步骤”；实际端口/密码由本机运行环境注入，不写入仓库。
> @dependencies: docs/2026-12-16-ES9迁移与WSL环境交接.md、deploy/images.env、WSL es9(9.5.7)/redis-single(8.2)/kafka4.4.0/cmt-pg18

## 1. 运行环境

- 应用：`pro-business-api-1.0.jar`（JDK 21，`--server.port=9902`，`-Xmx768m`）
- PG18（WSL `cmt-pg18`）：`127.0.0.1:5433`，库 `traffic`，schema `jl_data01`
- ES 9.5.7（WSL `es9`）：`127.0.0.1:9200`，`xpack.security.enabled=false`，清空索引后从零 bootstrap
- Redis 8.2（WSL `redis-single`）：`127.0.0.1:6379`
- Kafka 4.4.0（WSL `kafka4.4`）：`127.0.0.1:9092`（同步任务关闭，未阻塞启动）
- `TRAFFIC_AUTH_ENABLED=false`（本地免 JWT；`/api/v3/**` 为回环调用）
- Spring profile 默认值：动态数据源 master → `jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01`
- 启动日志确认 `ES connected: http://127.0.0.1:9200`，无 ES 相关 ERROR

## 2. 实测链路与结果（修复后复测）

| 步骤 | 请求 | 结果 |
|---|---|---|
| 状态 | `GET /api/v3/es/status` | `code=200`，`available=true`，版本 `9.5.7` |
| 就绪 | `GET /api/v3/es/readiness` | `code=200`，`ready=true` |
| 初始化模板/索引 | `POST /api/v3/es/bootstrap?monthsBack=1&monthsForward=0` | `code=200`，创建 3 个 `*-v2-202612` 物理索引 + `*-v2-read/write` 别名 |
| 映射校验 | `GET :9200/fee-records-v2-202612/_mapping` | `big_id`/`plate_core`/`vehicleplate`/`orgname` 均为 `keyword`（模板命中） |
| bulk 回灌（PG→ES） | `POST /api/v3/sync/backfill?table=fee&startTime=2026-12-14 09:40:00&endTime=2026-12-14 09:50:00` | 异步任务 `DONE`，ES `_count=1`；扩窗 `09:00~10:00` 后 `_count=6` |
| 查询接口 | `POST /api/v3/traffic/list`（`table=fee` 时间窗） | `code=200`，`total=6`，返回 6 行 |
| 车牌查询 | 同上 + `plate=鄂GBB624` / `plate=GBB6` | 精确与模糊均命中 1 行 |
| PIT 深分页 | `pageSize=2, keepPit=true` → 第二页回传 `pitId+searchAfter` | 第一页 2 行、`searchAfter=[1797212464000,"1797231353006887"]`；第二页返回下 2 行 |
| cutover 激活 | `POST /api/v3/es/cutover/activate`（独占测试索引，干净 readiness 报告） | `code=200`，别名由 `cutover-src-202612` 切到 `cutover-dst-202612` |
| cutover 回滚 | `POST /api/v3/es/cutover/rollback` | `code=200`，别名回滚到 `cutover-src-202612` |
| 查询引擎切换 | `POST /api/v3/es/activate?engine=es` | `code=200`，切换后 `/api/v3/traffic/list` 仍 `total=6`；随后切回 `legacy` |

测试结束后已停止 9902 进程，并删除测试索引、索引模板、ILM 策略；`redis-cli keys "trail:live:*"` 无残留。

## 3. 实测发现并修复的缺陷

1. **bootstrap 模板索引名不匹配（阻断查询排序）**
   - 现象：首次 bootstrap 后 `fee-records-v2-202612` 的 `big_id` 被动态映射为 `text`；`/api/v3/traffic/list` 报 `search_phase_execution_exception: illegal_argument_exception: text fields are not optimised for... sorting on big_id disabled`。
   - 根因：`pro-business-api/src/main/resources/es/v3/*_template.json` 的 `index_patterns` 仍是旧命名
     `snapshot-flow-20*/fee-records-20*/trail-fitting-20*`，而 `TrafficTable.monthlyIndex()` 写 `*-v2-*`，
     模板未命中导致动态映射。
   - 修复：三份模板 `index_patterns` 改为 `*-v2-*`，并把 `platenumber/orgname/plate_core/vehicleplate/envehicleid`
     的 `index/doc_values` 与 Flink `deploy/es/v2-*.json` 对齐；同步修正 `scripts/v3/es-init.ps1` 的索引基名与别名。
2. **PIT 深分页 `searchAfter` 无法原样回传**
   - 现象：`/api/v3/traffic/list` 返回的 `searchAfter` 是 Java API Client `FieldValue` 被 Jackson 序列化出的
     `{"any":false,"boolean":false,"double":0.0,"long":0,"string":null}` 结构，客户端无法回传翻页。
   - 修复：`TrafficSearchService.parseResponse` 将 `hit.sort()` 的 `FieldValue` 转为原生 JSON 值（`long/string/
     double/boolean`）；实测第二页可正常回传 `pitId+searchAfter`。
3. **snapshot 表回灌受 PG statement_timeout=60s 限制（环境限制，非代码缺陷）**
   - `/api/v3/sync/backfill?table=snapshot&startTime=...&endTime=...` 对
     `ods_rt_szdn_snapshot_flow_addcode` 执行时被 PG 取消（`canceling statement due to statement timeout`）：
     列存表按时间过滤仍需全表扫描，超过 60s。bulk 写入链路已由 fee 表回灌与 `Es9LiveSmokeIT` / Python 集成测试覆盖；
     生产对 snapshot 大批量回灌需缩短单批时间窗或提高服务端 `statement_timeout`。

## 4. 复现步骤

```powershell
# 1) 打包（JDK 21）
$env:JAVA_HOME='D:\jdk\temurin-21.0.12.1_1\jdk-21.0.12.1+1'
mvn -o -q -pl pro-business-api -am package -DskipTests

# 2) 启动（凭据由本机环境注入，勿写入仓库）
$env:SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01'
$env:SPRING_DATA_REDIS_HOST='127.0.0.1'; $env:SPRING_DATA_REDIS_PORT='6379'
$env:ELASTICSEARCH_HOST='127.0.0.1'; $env:ELASTICSEARCH_PORT='9200'
$env:TRAFFIC_AUTH_ENABLED='false'
java -Xmx768m -jar pro-business-api\target\pro-business-api-1.0.jar --server.port=9902

# 3) 通过 curl 依次调用 /api/v3/es/status、/api/v3/es/bootstrap、/api/v3/sync/backfill、
#    /api/v3/traffic/list（含 keepPit+searchAfter）、/api/v3/es/cutover/activate|rollback
```

## 5. 回归验证

- `mvn -o -pl pro-business-api -am test -Dtest='*TrafficSearch*Test,*TrafficEsIndex*Test,*Cutover*Test' -Dsurefire.failIfNoSpecifiedTests=false` → BUILD SUCCESS
- Python 侧 `tests/test_v2_p2.py` 44 passed、`tests/business/test_integration_es.py`（ES 9.5.7）6 passed

## 6. 云上 readonly-parity-cloud 回归（ES 9.5.7）

- 运行：`workflow_dispatch` `ref=docs/unified-lakehouse-v1`、`target_ref=docs/unified-lakehouse-v1`、
  `app=api`、`endpoint_set=readonly` → **run 49764607225 全 5 个 job success**
  （baseline + candidates python/go/rust/cpp）。
- baseline 质量门禁：`java-master endpoints=52 error=None circuit_breaker=0 status_zero=0`，
  说明 ES 9.5.7 服务端下新分支 `pro-business-api` 启动、认证 token、契约采集全部正常。
- 候选对拍：python/go/rust `passed=5/52`、cpp `passed=4/52`；差异集中在 `/base/**` 基准侧
  `401 UNAUTHENTICATED` vs 候选侧 `200`（新分支鉴权已启用，语言候选尚未对齐鉴权），属既有平台差异，
  与 ES 9.5.7 迁移无关。

### 云上 CI 适配踩坑与修复

1. `docker.1ms.run` 拉取 redis/postgres/ES 出现 TLS handshake timeout → workflow 新增 `pull_image`
   依次回退 1ms → daocloud → Docker Hub 并 tag 回固化基线名。
2. baseline `app.jar` 用 JDK8 启动报 `UnsupportedClassVersionError (class file version 61.0)` →
   `app=api` 改用 JDK 25 启动（Boot 4 要求 Java 17+），`app=backend` 仍保留 JDK8。
3. 此前 `_python.yml` integration 的 ES 镜像、`elasticsearch-py` 版本已同步到 9.x；
   `image_pins.py` 全部 ES 豁免移除后门禁 PASS。
