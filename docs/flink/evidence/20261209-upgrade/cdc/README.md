# CDC 3.7.0 × Flink 2.2.1 兼容性实测（2026-12-09）

对应文档：`docs/flink/23-组件升级与造数性能影响.md` §6.1。

## 要回答的两个问题

1. 用户给的 `flink-sql-connector-mysql-cdc-3.7.0-1.20.jar` 能不能在 Flink 2.2.1 上用？
2. `3.7.0-2.2` 能不能真的把 MySQL 快照 + binlog 增量读进来（不只是「建表成功」）？

## 环境

| 项 | 值 |
|---|---|
| MySQL | 8.4.13，`log_bin=ON`、`binlog_format=ROW`、`binlog_row_image=FULL`（见 `mysql-vars.txt`） |
| Flink | 2.2.1 / Java 21，会话集群 JM 640m + TM 1792m（metaspace 512m，4 slots） |
| 提交方式 | SQL Gateway（`flink:2.2.1-java21` 内 `sql-gateway.sh`，REST 8083）→ 集群 8081 |
| 驱动 | `mysql-connector-j-8.4.0.jar`（CDC 3.x 不自带，缺了直接 `ClassNotFoundException: com.mysql.cj.jdbc.Driver`） |

版本与 jar 明细见 `versions.txt`、`images.txt`、`java-version.txt`。

## 复现步骤

```bash
# 0) 两个 jar 从 Maven Central 取（版本见 versions.txt），放在 $JARS 下
JARS=~/cdc-jars && mkdir -p $JARS && cd $JARS
curl -O https://repo1.maven.org/maven2/org/apache/flink/flink-sql-connector-mysql-cdc/3.7.0-2.2/flink-sql-connector-mysql-cdc-3.7.0-2.2.jar
curl -O https://repo1.maven.org/maven2/com/mysql/mysql-connector-j/8.4.0/mysql-connector-j-8.4.0.jar

# 1) 造数：2000 行初始快照
docker exec -i cmt-mysql mysql -uroot -proot < mysql-ddl.sql

# 2) connector + 驱动放进集群 lib（JM 与 TM 都要，TM 才是真正加载 connector 的地方）
for c in cmt-flink-jm cmt-flink-tm; do
  docker cp $JARS/flink-sql-connector-mysql-cdc-3.7.0-2.2.jar $c:/opt/flink/lib/
  docker cp $JARS/mysql-connector-j-8.4.0.jar               $c:/opt/flink/lib/
done
docker restart cmt-flink-jm cmt-flink-tm

# 3) 起 SQL Gateway（gw-config.yaml 回连 cmt-flink-jm:8081，自身监听 8083）
docker run -d --name cmt-sqlgw --network cmt-bench \
  -v $PWD/gw-config.yaml:/opt/flink/conf/config.yaml \
  -v $JARS/flink-sql-connector-mysql-cdc-3.7.0-2.2.jar:/opt/flink/lib/:ro \
  -v $JARS/mysql-connector-j-8.4.0.jar:/opt/flink/lib/:ro \
  flink:2.2.1-java21 bash -lc "/opt/flink/bin/sql-gateway.sh start-foreground"

# 4) 提交作业（注意 -Drest.address：客户端配置会带进 gateway 会话）
docker run --rm --network cmt-bench -v $PWD:/cdc flink:2.2.1-java21 \
  bash -lc "/opt/flink/bin/sql-client.sh gateway -e cmt-sqlgw:8083 \
            -Drest.address=cmt-flink-jm -Drest.port=8081 -f /cdc/stream-print.sql"

# 5) 断言
docker logs cmt-flink-tm 2>&1 | grep -c '+I\['          # 快照行数（干净集群首次跑 = 2000；
                                                        #  本次先插了 2001~2003 做增量测试，故为 2003）
docker exec cmt-mysql mysql -uroot -proot cdcbench -e \
  "INSERT INTO t_trail SELECT MAX(id)+1,'京C00004',0,116.6,39.95,'2026-12-09 19:45:00','inc-4' FROM t_trail"
sleep 15 && docker logs cmt-flink-tm 2>&1 | grep -c '+I\['   # +1
```

## 结果

| 构建 | 建表 | 提交作业 | 结果 |
|---|---|---|---|
| `3.7.0-1.20` | 成功（工厂能发现） | **失败** | `ClassNotFoundException: org.apache.flink.streaming.api.functions.source.SourceFunction`，见 `1.20-run/gateway-stack.txt` |
| `3.7.0-2.2` | 成功 | 成功 | 快照 2,003 行 + binlog 增量 1 行 = **2,004**，见 `2.2-run/` |

`-1.20` 的失败点很明确：`MySqlTableSourceFactory.createDynamicTableSource(MySqlTableSourceFactory.java:131)`
引用了 `SourceFunction`。Flink 2.0 已删除这套 legacy Source API（只保留 FLIP-27），
所以**任何按 1.20 编译的 CDC 都不能在 2.x 上跑**，与 CDC 自身版本号无关。

`-2.2` 的验证不是「建表成功」而是端到端：

- `2.2-run/tm-print.log`：2,004 行 `+I[...]`，末行为 `+I[2004, 京C00004, 0, 2026-12-09T19:45]`；
- `2.2-run/metrics.json`：`Sink__print_sink[2].numRecordsIn = 2004`；
- `2.2-run/jobs-overview.json` / `job-detail.json`：作业 `RUNNING`，`Source: mysql_src -> Sink: print_sink`。

> 日志里的中文车牌显示为 `äº¬A...` 是容器 stdout 的 Latin-1 呈现问题，字节本身是 UTF-8，不影响数据。

## 文件

| 文件 | 说明 |
|---|---|
| `mysql-ddl.sql` | 建表 + 2000 行快照 |
| `stream-print.sql` | 验证作业（CDC source → print sink，5s checkpoint） |
| `1.20-run/client.log` | `-1.20` 提交时的客户端输出（末尾即报错） |
| `1.20-run/gateway-stack.txt` | Gateway 侧完整异常链（含 `MySqlTableSourceFactory:131`） |
| `sourcefunction-presence.txt` | 两个 Flink 版本的 `flink-dist` 里是否有 `SourceFunction.class` |
| `2.2-run/client.log` | `-2.2` 提交时的客户端输出 |
| `2.2-run/tm-print.log` | 2,004 行 `+I[`，快照 + 增量的原始证据 |
| `2.2-run/metrics.json` | sink 端累计 2,004 条 |
| `2.2-run/jobs-overview.json`、`job-detail.json` | 作业状态与拓扑 |
| `versions.txt`、`images.txt`、`java-version.txt`、`mysql-vars.txt` | 环境快照 |

## 两个容易踩的坑

1. **CDC 3.x 的 SQL connector 不打包 MySQL JDBC 驱动**。只放 connector jar 时建表能过，
   一读数据就 `ClassNotFoundException: com.mysql.cj.jdbc.Driver`，必须补 `mysql-connector-j`。
2. **SQL Gateway 的会话配置由客户端带入**。客户端容器用镜像默认 `rest.address: 0.0.0.0` 时，
   gateway 会拿这个地址去提交作业，报 `Connection refused: /0.0.0.0:8081`；
   提交时必须显式 `-Drest.address=<jobmanager>`。
