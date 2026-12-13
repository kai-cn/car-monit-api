#!/usr/bin/env bash
# ============================================================================
# PG18.7 + Citus 14.2 columnar：1 亿行造数 A/B（heap vs columnar）
#
# 回答的问题
# ----------
# 22/24 号文档的列存结论都是在 **100 万行** 档位测的（stripe 未写满、checkpoint
# 噪声占比高）。本脚本把档位抬到 **1 亿行**，验证三件事在真实规模下是否还成立：
#   1. 稳态写入吞吐 heap 与 columnar 差多少；
#   2. 体积压缩比是否仍是 ~10×；
#   3. 列存在"全表聚合"与"点查"两类查询上的真实差距（不是只看写入）。
#
# 口径
# ----
# * 数据文件**只生成一次**（`COPY ... TO`），两种存储读同一个文件，
#   避免"生成速度不同"污染 A/B；文件生成耗时单独记录，不计入写入窗口。
# * 两种存储用**逐字相同的 DDL**，只有存储引擎不同（`USING columnar`）。
# * 每轮之间 `TRUNCATE` + `CHECKPOINT`；`fsync=on`、`synchronous_commit=on`，
#   是持久化口径，不是"跑分口径"。
# * 容器内无法 `drop_caches`，第 1 轮是冷盘、第 2 轮起是热缓存。**表里明确标出**，
#   不要拿第 1 轮和后续轮次直接比。
#
# 用法
# ----
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 3
#   ./pg18-columnar-100m.sh --rows 1000000 --reps 2 --keep   # 快速自检
#
# 依赖：docker（镜像固定为 docker.1ms.run/library/postgres:18.7）、
#       citus 14.2（脚本内装，见 docs/flink/25 §1）
# ============================================================================
set -uo pipefail

ROWS=100000000
REPS=3
CONTAINER=pg18bench
PORT=55418
DB=bench
DEFAULT_OUT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/docs/flink/evidence/20261213-pg18-columnar-100m"
OUT_DIR="${OUT_DIR:-$DEFAULT_OUT}"
DATA_FILE=/tmp/bench_pg18.bin
PSQL=(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -X -q)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rows) ROWS="$2"; shift 2 ;;
    --reps) REPS="$2"; shift 2 ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --db) DB="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done

mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/bench-$ROWS.csv"
LOG="$OUT_DIR/bench-$ROWS.log"
: >"$LOG"
if [[ ! -f "$CSV" ]]; then
  echo "rows,storage,rep,seconds,rows_per_sec,table_bytes,bytes_per_row" >"$CSV"
fi

say() { echo "$@" | tee -a "$LOG"; }

# `docker exec` 失败时会把 "OCI runtime exec failed: ..." 打到 stdout，
# 一旦这个字符串被算术展开或喂给 bc，报的错是 `OCI: unbound variable` /
# `illegal character: :`——看起来像脚本语法错，实际是容器没了。
# 所有"取一个数"的地方都必须先过这一关。
require_num() {
  local what="$1" value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    say "FATAL: $what 不是数字（容器可能已退出）：${value:0:200}"
    exit 1
  fi
  printf '%s' "$value"
}

# ---------------------------------------------------------------------------
# 0. 建表：两份逐字相同，只有存储引擎不同
# ---------------------------------------------------------------------------
ddl() {
  local schema="$1" storage="$2"
  cat <<SQL
DROP SCHEMA IF EXISTS $schema CASCADE;
CREATE SCHEMA $schema;
CREATE TABLE $schema.fact_capture (
  event_id        text        NOT NULL,
  event_time      timestamptz NOT NULL,
  business_date   date        NOT NULL,
  facility_id     text        NOT NULL,
  plate_key       text        NOT NULL,
  plate_color     smallint    NOT NULL,
  vehicle_type    text        NOT NULL,
  lane_code       text        NOT NULL,
  speed_kph       numeric(6,2) NOT NULL,
  media_id        text,
  longitude       numeric(10,6),
  latitude        numeric(10,6),
  quality_flags   text,
  org_code        text        NOT NULL,
  road_code       text        NOT NULL,
  section_code    text        NOT NULL,
  raw_ref         text        NOT NULL
) $storage;
SQL
}

# 生成 SQL：确定性（同 --rows 同内容），不依赖 random()
gen_sql() {
  cat <<SQL
COPY (
  SELECT
    'HG' || lpad(g::text, 22, '0')                                AS event_id,
    TIMESTAMPTZ '2026-11-01 00:00:00+08'
      + ((g / 1000) % 2592000) * INTERVAL '1 second'              AS event_time,
    (DATE '2026-11-01' + (((g / 1000) % 2592000) / 86400))        AS business_date,
    'G' || lpad(((g::bigint * 7919) % 428)::text, 6, '0')         AS facility_id,
    md5(g::text)                                                  AS plate_key,
    ((g % 6))::smallint                                           AS plate_color,
    lpad(((g::bigint * 31) % 12)::text, 2, '0')                   AS vehicle_type,
    lpad(((g::bigint * 17) % 8)::text, 2, '0')                    AS lane_code,
    (60 + (g % 60))::numeric(6,2)                                 AS speed_kph,
    '01J' || lpad(to_hex(g), 23, '0')                             AS media_id,
    (113.0 + (g % 100000) / 100000.0)::numeric(10,6)              AS longitude,
    (23.0 + (g % 100000) / 100000.0)::numeric(10,6)               AS latitude,
    CASE WHEN g % 97 = 0 THEN '{OK,DEGRADED}' ELSE '{OK}' END     AS quality_flags,
    'O' || lpad(((g::bigint * 13) % 37)::text, 4, '0')            AS org_code,
    'R' || lpad(((g::bigint * 29) % 97)::text, 6, '0')            AS road_code,
    'S' || lpad(((g::bigint * 41) % 211)::text, 6, '0')           AS section_code,
    'bronze://device-raw-data/3/' || g::text                      AS raw_ref
  FROM generate_series(1, $ROWS) g
) TO '$DATA_FILE' WITH (FORMAT binary)
SQL
}

say "== PG18 columnar 1e8 bench =="
say "rows=$ROWS reps=$REPS container=$CONTAINER out=$OUT_DIR"
say "started_at=$(date -Is)"

# 预检：容器必须在跑、citus_columnar 必须已装。不预检的话第一个失败会
# 出现在 COPY 中途，前面几分钟的造数全白费。
if ! docker exec "$CONTAINER" true 2>/dev/null; then
  say "FATAL: 容器 $CONTAINER 不可用。先跑 scripts/pg18-bench-setup.sh"
  exit 1
fi
ext=$("${PSQL[@]}" -Atc "SELECT extversion FROM pg_extension WHERE extname='citus_columnar'" 2>&1)
if [[ -z "$ext" ]]; then
  say "FATAL: citus_columnar 未安装。先跑 scripts/pg18-bench-setup.sh"
  exit 1
fi

"${PSQL[@]}" <<SQL 2>&1 | tee -a "$LOG"
SELECT version();
SELECT extversion FROM pg_extension WHERE extname='citus_columnar';
SQL

# ---------------------------------------------------------------------------
# 1. 生成数据文件（只做一次，不计入写入窗口）
# ---------------------------------------------------------------------------
if [[ ! -s /tmp/bench_pg18.bin ]] || [[ "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null || echo 0)" == "0" ]]; then
  say "-- 生成数据文件（不计入写入吞吐）"
  start=$(date +%s.%N)
  "${PSQL[@]}" -c "$(gen_sql)" 2>&1 | tee -a "$LOG"
  end=$(date +%s.%N)
  gen_sec=$(echo "$end - $start" | bc)
  size=$(require_num "数据文件大小" "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null)")
  say "-- 生成耗时 ${gen_sec}s，文件 $((size / 1024 / 1024)) MiB，$((size / ROWS)) B/行（binary COPY）"
  echo "gen_seconds=$gen_sec,file_bytes=$size" >>"$OUT_DIR/gen-$ROWS.txt"
else
  size=$(require_num "数据文件大小" "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null)")
  say "-- 复用已有数据文件：$((size / 1024 / 1024)) MiB"
fi

# ---------------------------------------------------------------------------
# 2. 写入 A/B
# ---------------------------------------------------------------------------
run_one() {
  local schema="$1" storage="$2" rep="$3" label="$4"
  "${PSQL[@]}" -c "$(ddl "$schema" "$storage")" >>"$LOG" 2>&1
  "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

  local t0 t1 sec rps bytes bpr
  t0=$(date +%s.%N)
  "${PSQL[@]}" -c "COPY $schema.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
  t1=$(date +%s.%N)
  sec=$(echo "$t1 - $t0" | bc)
  rps=$(echo "scale=0; $ROWS / $sec" | bc)
  bytes=$(require_num "表体积" "$("${PSQL[@]}" -Atc "SELECT pg_total_relation_size('$schema.fact_capture')" 2>&1)")
  bpr=$(echo "scale=1; $bytes / $ROWS" | bc)
  say "-- [$label r$rep] $(printf '%.3f' "$sec")s  ${rps} 行/s  $((bytes / 1024 / 1024)) MiB  ${bpr} B/行"
  echo "$ROWS,$storage,$rep,$sec,$rps,$bytes,$bpr" >>"$CSV"
}

for rep in $(seq 1 "$REPS"); do
  run_one bench_heap "" "$rep" heap
done
for rep in $(seq 1 "$REPS"); do
  run_one bench_col "USING columnar" "$rep" columnar
done

# ---------------------------------------------------------------------------
# 3. 查询对比（两份表都在，数据相同）
# ---------------------------------------------------------------------------
say ""
say "== 查询对比（heap vs columnar，同数据） =="
# 用 psql 的 \timing 取**服务端执行时间**，不把 psql 启动（~60ms）算进去——
# 否则毫秒级的点查会被启动开销淹没，列存与 heap 看起来一样快。
query() {
  local schema="$1" label="$2" sql="$3" pass ms sec out
  for pass in 1 2; do
    out=$(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -X -q 2>&1 <<SQL
\timing on
SET max_parallel_workers_per_gather = 4;
$sql;
SQL
)
    ms=$(echo "$out" | grep -oE 'Time: [0-9.]+ ms' | tail -1 | grep -oE '[0-9.]+')
    if [[ -z "$ms" ]]; then
      say "  [$label#$pass] 取时间失败，输出：$(echo "$out" | tail -3)"
      continue
    fi
    sec=$(echo "scale=4; $ms / 1000" | bc)
    say "  [$label#$pass] $(printf '%.4f' "$sec")s"
    echo "$label#$pass,$sec" >>"$OUT_DIR/queries-$ROWS.csv"
  done
}

echo "query,seconds" >"$OUT_DIR/queries-$ROWS.csv"
for schema in bench_heap bench_col; do
  label=${schema#bench_}
  # Q1 单日按门架聚合（Gold 5m 主题的典型形态）
  query "$schema" "$label:agg_1d" \
    "SELECT facility_id, count(*), sum(speed_kph) FROM $schema.fact_capture
     WHERE business_date = DATE '2026-11-15' GROUP BY 1"
  # Q2 全表去重计数（大屏"全省总流量"口径）
  query "$schema" "$label:count_distinct" \
    "SELECT count(DISTINCT plate_key) FROM $schema.fact_capture WHERE business_date BETWEEN DATE '2026-11-01' AND DATE '2026-11-07'"
  # Q3 点查（详情页）
  query "$schema" "$label:point" \
    "SELECT event_id, speed_kph FROM $schema.fact_capture WHERE event_id = 'HG' || lpad(($ROWS/2)::text, 22, '0')"
done

say ""
say "finished_at=$(date -Is)"
say "CSV: $CSV"
[[ "${KEEP:-0}" == "1" ]] || say "（保留两份表以便复核；清理：DROP SCHEMA bench_heap, bench_col CASCADE）"
