# WSL 环境与服务清单

- 更新时间：2026-12-02 19:00（复核人：Agent）
- 适用范围：本机开发/联调环境。生产部署不适用本文。
- 一句话：**本机全部中间件都跑在 WSL2 里**（Docker 容器 + 原生 systemd），
  Windows 侧通过 `127.0.0.1` 直连，不需要在 Windows 上再装一套。

---

## 0. 先纠正一个此前的错误记录

早期文档（`03-端到端验证报告.md`、`06-任务现状与交接.md` 的旧版本）写过
「本机无 Docker、无 GaussDB、WSL 被安全策略禁用」——**这个说法是错的**，必须废弃：

- 本机**有** Docker、**有** openGauss 3.0、**有** Kafka 4.0、**有** Redis、**有** ES 7.17；
- 真实情况是：**Agent 的沙箱把 `wsl.exe` 列入了程序黑名单**，
  所以 Agent 不能执行 `wsl -d openEuler ...` 这类命令；这不等于环境不存在；
- 但 WSL 用的是 `networkingMode=mirrored`，**服务端口从 Windows 侧完全可达**，
  因此 Agent 可以（也只能）通过 `127.0.0.1:<port>` 访问这些服务。

结论：需要进 WSL 内部操作（`docker`、`systemctl`、文件路径 `/srv/...`）时，
由**用户**在 WSL 终端执行，或把命令贴给用户代跑；纯 TCP/JDBC/HTTP 的联调 Agent 可直接做。

---

## 1. 发行版与资源

| 项 | 值 | 备注 |
|---|---|---|
| 发行版 | `openEuler-24.03-LTS-SP4` | `wsl -l -v` 可见 |
| 网络模式 | `mirrored` | Windows `localhost` 直达容器 |
| 内存 | 记录不一致：`wsl-stateful-services-optimization.md` 写 8GB，`self-hosted-runner-wsl-openeuler.md` 写 `.wslconfig memory=10GB` | **以 `free -g` 实测为准**，跑重负载前先确认 |
| CPU | 8 | `.wslconfig processors=8` |
| 磁盘 | 可用约 920G | 空间不是瓶颈 |

> 资源预算（8GB 口径）：DB 2.5G + ES/Kafka/Redis 0.9G + JVM 1.5G + 系统 1G ≈ 5.9G。
> 跑 Flink 作业或大批量造数前，先停掉不用的容器，否则容易触发 OOM 或 WSL 被顶爆。

---

## 2. 服务清单（2026-12-02 端口复核：全部可达）

| 服务 | 形态 | 容器/单元 | 端口 | 数据目录 | 供谁用 |
|---|---|---|---|---|---|
| openGauss 3.0 | Docker，host 网络 | `gauss3.0` | **5432** | `/data/opengauss` | `pro-business-api` 主库 `RuoYi`（含 `jl_data01` schema） |
| MySQL 8.0.30 | Docker，host 网络 | `mysql8.0` | **3307** | `/srv/mysql_wsl/data` | `car-monit-backend` 主库 `carmonitdb` |
| Redis 8.10.3 | 原生 systemd | `redis-single.service` | **6379** | `/srv/redis/data/single` | api/backend 共享缓存、JWT、轨迹实时副本 |
| Kafka 4.0 | Docker，host 网络 | `kafka4.0` | **9092** | named volume | IoTDA 流水入口，`device-raw-data` |
| Elasticsearch 7.17.13 | Docker，host 网络 | `es7` | **9200** | `/srv/es/data` | 流水/轨迹检索 |
| api（Spring Boot） | WSL 内 JVM | 手动/systemd | 9902（验证常用 **19902**） | — | 数据层 |
| backend（Spring Boot） | WSL 内 JVM | 手动/systemd | 9989 | — | 管理后台/大屏 |

2026-12-02 19:00 实测：

```text
9092 OPEN   5432 OPEN   3307 OPEN   6379 OPEN   9200 OPEN
9902 closed 9989 closed   ← 两个应用当前未启动
ES: 7.17.13, cluster=docker-cluster, status=green, 3 shards
openGauss: 端口可达，用 gaussdb 空密码连接返回 "Invalid username/password"（需正确密码）
```

备份目录：`/srv/backups/`（MySQL `mysqldump`、GaussDB 物理 tar、Redis tar，保留 7 天）。

---

## 3. 从 Windows 侧访问

因为 mirrored 网络，Windows 上直接用 `127.0.0.1`：

```bash
# openGauss（注意：这是 api 的真实业务库，不要 DROP/TRUNCATE）
psql "host=127.0.0.1 port=5432 dbname=RuoYi user=gaussdb"

# MySQL
mysql -h127.0.0.1 -P3307 -uroot -p carmonitdb

# Redis / ES
redis-cli -h 127.0.0.1 -p 6379 ping
curl -s http://127.0.0.1:9200/_cluster/health?pretty
```

JDBC（轨迹链路用）：

```text
jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01
```

---

## 4. 轨迹链路接真实环境怎么跑

`car-monit-flink` 默认用内嵌 Kafka + 内嵌 PG（为了无依赖可复现）。接本机真实服务时：

```bash
cd car-monit-flink

# 0) 先自检工具链本身（内嵌 PG，不需要任何凭据）：验证 DDL 与探针逻辑可用
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar dbcheck --embedded=true --sql-dir=deploy/sql

# 1) 目标库兼容性自检（在临时 schema 里跑全部 DDL + text[]/upsert/分区/unnest，跑完即删）
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar dbcheck \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/RuoYi' \
  --jdbc-user=gaussdb --jdbc-password='***' \
  --sql-dir=deploy/sql
```

`dbcheck` 的 8 个探针：建临时 schema → 跑完 `deploy/sql` 全部 DDL → `text[]` 写入回读 →
`ON CONFLICT` 幂等（ODS `big_id`）→「DELETE+INSERT」幂等（轨迹表**无唯一键**）→
`RANGE` 分区与裁剪 → `unnest(text[]) + elem::json->>'x'`（API 侧逃费分析写法）→
`array_length/md5/interval`。跑完自动 `DROP SCHEMA ... CASCADE`。

> 2026-12-02 实测：`--embedded=true`（内嵌 PG 15）8 项全 PASS。
> 该结果只证明 DDL 与探针在 PG 方言下成立；**openGauss 上仍需跑一次真实自检**（需密码）。

```bash
# 2) 建表（幂等，可重复执行；会写 jl_data01 schema）
PGHOST=127.0.0.1 PGPORT=5432 PGUSER=gaussdb PGPASSWORD='***' PGDATABASE=RuoYi \
  ./scripts/init-db.sh

# 3) 向真实 Kafka 投递模拟流水
java -jar flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar \
  --mode=produce --kafka.servers=127.0.0.1:9092 --rate=20 --duration=600

# 4) 提交 Flink 作业（本地 mini-cluster 或 WSL 内 Flink 集群）
java -cp flink-trail-job/target/flink-trail-job-1.0.0.jar \
  com.ruoyi.flink.job.TrailPipelineJob \
  --kafka.bootstrap.servers=127.0.0.1:9092 \
  --jdbc.url='jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01' \
  --jdbc.username=gaussdb --jdbc.password='***' \
  --redis.enabled=true --redis.host=127.0.0.1

# 5) 校验 + 地图
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar verify \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password='***' --report=target/verify-real.txt
```

**安全约束（务必遵守）**：

1. `jl_data01` 是 api 的真实 schema，**只允许 CREATE/INSERT/UPDATE**，
   禁止 `DROP TABLE`、`TRUNCATE`、`DELETE`（除非明确知道在删测试数据）；
2. 想验证 DDL 兼容性又不想碰业务表，用 `dbcheck`（临时 schema，自动清理）；
3. 大批量造数（`gen-data.sh`）会写入数千万行，**先确认这是测试库**；
4. openGauss 有登录失败次数限制（默认 10 次锁定），**不要反复试密码**。

---

## 5. 在 WSL 里操作（需用户在 WSL 终端执行）

```bash
# 服务状态
docker ps --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'
systemctl status redis-single

# 启动/停止
docker start gauss3.0 mysql8.0 kafka4.0 es7
docker stop  kafka4.0 es7          # 跑 native-image / 重负载前释放内存

# Kafka topic
docker exec kafka4.0 kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --list
docker exec kafka4.0 kafka-console-consumer.sh --bootstrap-server 127.0.0.1:9092 \
  --topic device-raw-data --max-messages 3

# openGauss
docker exec -it gauss3.0 gsql -d RuoYi -U gaussdb -W '***' -c '\dn'
```

> 统一启动脚本（WSL 内）：`runtime-logs/wsl-start-all-services.sh`；
> 快速体检：`runtime-logs/wsl-quick-check.sh`。启动顺序：
> docker → mysql/gauss/redis → es/kafka → api(9902) → backend(9989)。

---

## 6. 已知环境坑

| 坑 | 现象 | 处理 |
|---|---|---|
| Agent 沙箱禁用 `wsl.exe` | Agent 执行 `wsl -d ...` 被安全策略拦截 | 由用户在 WSL 终端执行；Agent 走 `127.0.0.1` 的 TCP |
| ES 早期无数据卷 | 容器重建索引全丢 | 已改 `/srv/es/data`（2026-12-01 完成） |
| Kafka advertised 曾写死 `172.18.0.1` | WSL 重启后客户端拿到失效地址 | 已改 host 网络 + `127.0.0.1:9092` |
| 容器 `restart=no` | 重启后服务不自恢复 | 已改 `unless-stopped` |
| Redis `allkeys-lru` | 会淘汰登录态 | 已改 `volatile-lru` |
| openGauss 默认可吃 12G | 与 ES/Kafka 抢内存 | 未限制，实测仅 392M，重负载时注意 |
| 端口 9902 被 `[::]:9902` 占用 | `ss -lntp` 看不到 | 验证统一用 19902 |
| 内嵌 PG 曾写满系统盘 | e2e 反复运行 C 盘耗尽 | 已改 `car-monit-flink/target/embedded-pg/` |

---

## 7. 参考

- `car-monit-backend-new/docs/wsl-stateful-services-optimization.md`（服务盘点与优化方案，2026-12-01）
- `car-monit-backend-new/docs/self-hosted-runner-wsl-openeuler.md`（WSL 发行版、runner 接入）
- `car-monit-backend-new/docs/ops-runbook-v3.md`（运维手册）
