#!/usr/bin/env bash
# 2500 万 opt2 模拟器真实造数与性能实测一键复现顺序
# 注意：本流程会清空目标 4 张表（snapshot / fee / fee_ext / trail）的旧数据！
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="$ROOT/docs/flink/evidence/20261226-opt2-25m-perf"
export PGPASSWORD=pg-test-2026

mkdir -p "$OUT"/{logs,scripts,screenshots,exports}

# 0. 容器与构建（幂等）
bash "$ROOT/deploy/repro/00_start_containers.sh"
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
  mvn -o -q -pl flink-trail-simulator -am -DskipTests package)

# 1. 清空旧数据、删除非 PK 二级索引（COPY 提速 40 倍的关键）、重建月分区
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 <<'SQL'
TRUNCATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode,
               jl_data01.ods_lwzxsfsj_fee_records_01,
               jl_data01.ods_lwzxsfsj_fee_records_01_ext,
               jl_data01.zdata_trail_fitting;
DROP INDEX IF EXISTS jl_data01.uq_opt2_flow_gantry_datauuid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time_btree;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_section_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
ALTER TABLE jl_data01.zdata_trail_fitting DROP CONSTRAINT IF EXISTS uq_opt2_trail_fitting_cid_extime;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_cid;
DO $$
DECLARE r record; m date; v_start date; v_end date;
BEGIN
  FOR r IN SELECT c.relname FROM pg_inherits i JOIN pg_class c ON c.oid=i.inhrelid
           WHERE i.inhparent='jl_data01.zdata_trail_fitting'::regclass
  LOOP
    EXECUTE format('DROP TABLE IF EXISTS jl_data01.%I', r.relname);
  END LOOP;
  FOR m IN SELECT generate_series('2025-08-01'::date, '2026-01-01'::date, interval '1 month')::date
  LOOP
    v_start := date_trunc('month', m)::date;
    v_end   := (v_start + interval '1 month')::date;
    EXECUTE format('CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
                   'zdata_trail_fitting_p' || to_char(v_start,'YYYYMM'), v_start::text, v_end::text);
  END LOOP;
END $$;
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_pdefault
    PARTITION OF jl_data01.zdata_trail_fitting DEFAULT;
SQL

# 2. flink 模拟器 bulk opt2 造数：snapshot / fee / fee_ext / trail 各 2500 万行（100M 合计）
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/opt/jdks/jdk21 /opt/jdks/jdk21/bin/java -Xmx2g \
  -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=gantry,fee --seed-trails=true \
  --table-rows=gantry=25000000,fee=25000000,trail=25000000 --rows=25000000 \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads=8 --vehicle-pool=200000 --copy-format=binary --commit-rows=200000 --skip-analyze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) | tee "$OUT/logs/generate-25m-simulator.log"

# 3. 重建二级索引并 ANALYZE（约 25~30 分钟）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -f "$ROOT/deploy/repro/65_opt2_25m_postload.sql" \
  2>&1 | tee "$OUT/logs/postload-indexes.log"

# 4. 启动三端服务（脚本已带安全超时与分页健康检查）
LOG_DIR=/tmp/cmt-logs bash "$ROOT/deploy/repro/10_start_services.sh" --skip-build

# 5. 接口/导出基准 + 真实浏览器实测
# 注意：67 不要在连续触发后端 5s 列表超时的脚本之后立即执行（会撞 30s CIRCUIT_OPEN 冷却窗口）。
python3 "$ROOT/deploy/repro/66_perf_25m_bench.py"
python3 "$ROOT/deploy/repro/67_frontend_25m.py"
# 可选诊断/复测补充（详见 docs/flink/55 报告 §12）：
#   69_trail_fix_rebench.py    轨迹 Mapper 修复后详情/envehicleid 复测（注意 90d 模糊 LIKE >600s）
#   70_backend_lists_10.py     pageSize=10 Backend 列表干净复测（熔断安全版，勿紧接在 67 前跑）
#   71_trail_remaining.py      归档 69 日志已测项并补齐 trail_fix_after 结构化记录
