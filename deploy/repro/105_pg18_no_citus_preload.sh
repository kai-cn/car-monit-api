#!/usr/bin/env bash
# ============================================================================
# 105_pg18_no_citus_preload.sh
#
# 目的：修复 Debezium 在 PG18 上的 "initial schema load" 失败：
#   Debezium/JDBC 的 DatabaseMetaData.getColumns 会发一条 pg_class 自连接 + pg_description
#   的元数据 SQL；本机 PG18 镜像预载了 Citus 14.2（shared_preload_libraries=citus），
#   Citus 的规划器钩子在这条 SQL 上直接报
#     ERROR: negative bitmapset member not allowed
#   最小复现（无需 JDBC）：
#     explain select count(*) from pg_class c
#       left join pg_class dc on dc.oid=c.oid and dc.relname='pg_class';
#   逐版本验证 pgjdbc 42.7.3 / 42.7.7 / 42.7.14 全部报同一个错 → 不是驱动问题，
#   也不是 pgjdbc 查询写法问题（该 SQL 十年未变），而是 Citus-on-PG18 的规划器缺陷。
#
# 修复方式（最小侵入）：重建容器，仅去掉 shared_preload_libraries=citus，
#   其余 -c 参数、数据目录、端口、环境变量与原子容器完全一致；
#   Citus 未参与业务（pg_dist_partition 为 0 行，三表 relam 均为 heap），
#   但其 sql_drop 事件触发器 citus_cascade_to_partition() 会在无预载时对 DROP 报错，
#   因此先 DISABLE 该事件触发器（Citus 不使用，禁用无副作用）。
#   原子容器保留为 cmt-pg18-citus-old，可回滚。
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables/logs/21-*
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
PG_IMAGE="${PG_IMAGE:-car-monit/pg18-citus:14.2}"
mkdir -p "$EV/logs" "$EV/scripts"
cp "$REPO_ROOT/deploy/repro/105_pg18_no_citus_preload.sh" "$EV/scripts/" 2>/dev/null || true
exec > >(tee -a "$EV/logs/21-pg18-no-citus.log") 2>&1

echo "== 0. 现状：Citus 是否参与业务 =="
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t -c \
  "select 'distributed_tables='||count(*) from pg_dist_partition" \
  -c "select 'non_heap_tables='||count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace
      join pg_am am on am.oid=c.relam
      where n.nspname in ('jl_data01','carmonit') and c.relkind='r' and am.amname<>'heap'" \
  -c "select 'preload='||setting from pg_settings where name='shared_preload_libraries'"

echo "== 1. 禁用 Citus 的 sql_drop 事件触发器（无预载时它会拦住 DROP） =="
docker exec cmt-pg18 psql -U postgres -d traffic -X -v ON_ERROR_STOP=1 -c \
  "alter event trigger citus_cascade_to_partition disable;"
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t -c \
  "select evtname||' enabled='||evtenabled::text from pg_event_trigger"

echo "== 2. 停掉旧的 CDC / Outbox Relay（避免重启期间刷错误日志） =="
pkill -f 'flink-trail-cdc.*mode=cdc' 2>/dev/null || true
pkill -f 'flink-trail-cdc.*mode=outbox' 2>/dev/null || true
sleep 2
ps -ef | grep -E 'flink-trail-cdc' | grep -v grep || echo "CDC 进程已全部停止"

echo "== 3. 记录原子容器配置（回滚依据） =="
docker inspect cmt-pg18 --format 'image={{.Config.Image}}
cmd={{json .Config.Cmd}}
net={{.HostConfig.NetworkMode}}
restart={{json .HostConfig.RestartPolicy}}
shm={{.HostConfig.ShmSize}}
{{range .Mounts}}mount {{.Type}} {{.Source}} -> {{.Destination}}
{{end}}{{range .Config.Env}}env {{println .}}{{end}}' \
  > "$EV/logs/21-pg18-old-container.txt"
cat "$EV/logs/21-pg18-old-container.txt"

echo "== 4. 重建容器（去掉 shared_preload_libraries=citus，其余参数不变） =="
docker stop -t 60 cmt-pg18 >/dev/null
docker rename cmt-pg18 cmt-pg18-citus-old
docker run -d --name cmt-pg18 --network host --restart unless-stopped --shm-size=64m \
  -v /srv/pg18/data:/var/lib/postgresql/data \
  -v 386e2ac6f93b4c7b1593d3384f627f4836c238774ad737cd474694601a536b76:/var/lib/postgresql \
  -e PGDATA=/var/lib/postgresql/data/pgdata -e PGPORT=5433 \
  -e POSTGRES_DB=traffic -e POSTGRES_PASSWORD=pg-test-2026 -e TZ=Asia/Shanghai \
  "$PG_IMAGE" postgres \
  -c shared_buffers=4GB -c work_mem=32MB -c maintenance_work_mem=1GB \
  -c max_wal_size=8GB -c checkpoint_timeout=10min -c max_parallel_workers_per_gather=4 \
  -c fsync=on -c synchronous_commit=on -c full_page_writes=on

echo "== 5. 等待就绪 =="
for i in $(seq 1 60); do
  if docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t -c 'select 1' >/dev/null 2>&1; then
    echo "PG 就绪（${i}s）"; break
  fi
  sleep 1
done
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t -c "select version()"
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t \
  -c "select 'preload=['||setting||']' from pg_settings where name='shared_preload_libraries'" \
  -c "select 'wal_level='||setting from pg_settings where name='wal_level'"

echo "== 6. 验证修复：最小 SQL + pgjdbc getColumns =="
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t -c \
  "explain (costs off) select count(*) from pg_class c left join pg_class dc on dc.oid=c.oid and dc.relname='pg_class';" \
  | head -3

cat > /tmp/MetaTest.java <<'EOF'
import java.sql.*;
public class MetaTest {
  public static void main(String[] a) throws Exception {
    Class.forName("org.postgresql.Driver");
    try (Connection c = DriverManager.getConnection("jdbc:postgresql://127.0.0.1:5433/traffic", "postgres", "pg-test-2026")) {
      DatabaseMetaData md = c.getMetaData();
      System.out.println("driver=" + md.getDriverVersion() + " server=" + md.getDatabaseProductVersion());
      try (ResultSet rs = md.getColumns(null, "jl_data01", "ods_rt_szdn_snapshot_flow_addcode", null)) {
        int n = 0; while (rs.next()) n++;
        System.out.println("getColumns(schema,table) ok, cols=" + n);
      }
      try (ResultSet rs = md.getColumns(null, null, null, null)) {
        int n = 0; while (rs.next()) n++;
        System.out.println("getColumns(all) ok, cols=" + n);
      }
    }
  }
}
EOF
rm -rf /tmp/mt && mkdir -p /tmp/mt && javac -d /tmp/mt /tmp/MetaTest.java
java -cp "/tmp/mt:$HOME/.m2/repository/org/postgresql/postgresql/42.7.14/postgresql-42.7.14.jar" MetaTest

echo "== 7. 数据完整性（三表行数 / 复制槽 / 发布） =="
docker exec cmt-pg18 psql -U postgres -d traffic -X -A -t \
  -c "select 'snapshot='||count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode" \
  -c "select 'fee='||count(*) from jl_data01.ods_lwzxsfsj_fee_records_01" \
  -c "select 'trail='||count(*) from jl_data01.zdata_trail_fitting" \
  -c "select 'slot '||slot_name||' active='||active from pg_replication_slots" \
  -c "select 'pub '||pubname from pg_publication"

echo "[105] done"
