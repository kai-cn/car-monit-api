#!/usr/bin/env bash
# ============================================================================
# 表结构字段设计优化 A/B：legacy（现行 17 列） vs compact（紧凑类型 + 列序重排）
#
# 为什么单独一个脚本
# ------------------
# 27–29 号已经证明「主键形态」是 1 亿行写入的第一变量（随机 UUID → 有序雪花 16.95×）。
# 本轮只问第二个问题：**在主键已换成雪花 bigint 的前提下，其余 16 个字段的类型设计
# 还能省多少存储、索引和 WAL？**
#
# 两套表逐列同语义、同数据分布、同主键、同索引定义（除键类型随字段一起压缩），
# 唯一自变量是「字段类型 + 列序」：
#
#   legacy（优化前）                      compact（优化后）
#   event_id        bigint                event_id        bigint        （不变）
#   event_time      timestamptz           event_time      timestamptz   （不变）
#   business_date   date                  business_date   date          （不变，分区键）
#   facility_id     text  'G000123'       facility_id     integer       （字典码）
#   plate_key       text  md5 32 字符     plate_key       bytea(16)     （原始摘要，不再存 hex）
#   plate_color     smallint              plate_color     smallint
#   vehicle_type    text  '01'..'12'      vehicle_type    smallint
#   lane_code       text  '00'..'07'      lane_code       smallint
#   speed_kph       numeric(6,2)          speed_kph       smallint      （0.01 km/h 定点）
#   media_id        text  26 字符 ULID    media_id        uuid          （128 位原生）
#   longitude       numeric(10,6)         longitude       integer       （1e-6 度定点）
#   latitude        numeric(10,6)         latitude        integer       （1e-6 度定点）
#   quality_flags   text  '{OK,...}'      quality_flags   smallint      （位图）
#   org_code        text  'O0037'         org_code        smallint
#   road_code       text  'R000097'       road_code       smallint
#   section_code    text  'S000211'       section_code    smallint
#   raw_ref         text  33–41 字符 URI  raw_ref_id      bigint        （前缀外置，只存序号）
#
# compact 的列序按 PG 对齐规则重排（8 字节 → 4 字节 → 2 字节 → varlena），
# 把行头 23 字节之后的对齐空洞压到 1 字节。
#
# 口径
# ----
#   --schema legacy|compact   两套表定义（见 ddl_legacy / ddl_compact）
#   --indexes pk|4            pk = 仅主键（1 亿行唯一能跑完的形态）；
#                             4  = 主键 + 3 棵二级索引（与 25/29 号同口径，25M 用）
#   --rows / --reps / --span-days / --out / --skip-queries / --queries-only
#
# 数据文件按 schema 分开（/tmp/schemaopt_<schema>_<rows>_span<days>d.bin）：
# 两套表的列类型不同，binary COPY 的字节布局也不同，复用文件不会报错但会得到错误数据。
#
# 依赖：docker（镜像 car-monit/pg18-citus:14.2）、容器 pg18bench（scripts/pg18-bench-setup.sh）
# ============================================================================
set -uo pipefail

ROWS=100000000
REPS=1
SCHEMA_MODE=legacy
INDEX_MODE=pk
SPAN_DAYS=30
CONTAINER=pg18bench
DB=bench
SKIP_QUERIES=0
QUERIES_ONLY=0
KEEP=0

REPO_ROOT="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$REPO_ROOT" ]]; then
  echo "FATAL: 当前目录不在 git 仓库内，请用 --out 指定输出目录" >&2
  exit 1
fi
OUT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --schema) SCHEMA_MODE="$2"; shift 2 ;;
    --rows) ROWS="$2"; shift 2 ;;
    --reps) REPS="$2"; shift 2 ;;
    --indexes) INDEX_MODE="$2"; shift 2 ;;
    --span-days) SPAN_DAYS="$2"; shift 2 ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --db) DB="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --skip-queries) SKIP_QUERIES=1; shift ;;
    --queries-only) QUERIES_ONLY=1; shift ;;
    --keep) KEEP=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

case "$SCHEMA_MODE" in
  legacy|compact) ;;
  *) echo "FATAL: --schema 只能是 legacy|compact" >&2; exit 2 ;;
esac
case "$INDEX_MODE" in
  pk|4) ;;
  *) echo "FATAL: --indexes 只能是 pk|4" >&2; exit 2 ;;
esac

SPAN_SEC=$((SPAN_DAYS * 86400))
SCHEMA="bench_${SCHEMA_MODE}"
DATA_FILE="/tmp/schemaopt_${SCHEMA_MODE}_${ROWS}_span${SPAN_DAYS}d.bin"
[[ -n "$OUT_DIR" ]] || OUT_DIR="$REPO_ROOT/docs/flink/evidence/20261216-schema-opt"
mkdir -p "$OUT_DIR"

SUFFIX="${SCHEMA_MODE}-${INDEX_MODE}"
CSV="$OUT_DIR/bench-$ROWS-$SUFFIX.csv"
LOG="$OUT_DIR/bench-$ROWS-$SUFFIX.log"
QCSV="$OUT_DIR/queries-$ROWS-$SUFFIX.csv"
PWCSV="$OUT_DIR/prewarm-$ROWS-$SUFFIX.csv"
IXCSV="$OUT_DIR/index-$ROWS-$SUFFIX.csv"
EXPLAIN="$OUT_DIR/explain-$ROWS-$SUFFIX.txt"

PSQL=(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -X -q)
PSQLT=(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -X -q)

if [[ -s "$LOG" ]]; then
  printf '\n===== 新的一轮 %s =====\n' "$(date -Is)" >>"$LOG"
fi
say() { echo "$@" | tee -a "$LOG"; }

require_num() {
  local what="$1" value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "FATAL: $what 不是数字（容器可能已退出）：${value:0:200}" >&2
    kill -TERM $$ 2>/dev/null || true
    exit 1
  fi
  printf '%s' "$value"
}

# ---------------------------------------------------------------------------
# 0. 两套表定义：同语义、同列数（17），只差类型与列序
# ---------------------------------------------------------------------------
ddl() {
  local schema="$1" mode="$2"
  echo "DROP SCHEMA IF EXISTS $schema CASCADE;"
  echo "CREATE SCHEMA $schema;"
  if [[ "$mode" == "legacy" ]]; then
    cat <<SQL
CREATE TABLE $schema.fact_capture (
  event_id        bigint        NOT NULL,
  event_time      timestamptz   NOT NULL,
  business_date   date          NOT NULL,
  facility_id     text          NOT NULL,
  plate_key       text          NOT NULL,
  plate_color     smallint      NOT NULL,
  vehicle_type    text          NOT NULL,
  lane_code       text          NOT NULL,
  speed_kph       numeric(6,2)  NOT NULL,
  media_id        text,
  longitude       numeric(10,6),
  latitude        numeric(10,6),
  quality_flags   text,
  org_code        text          NOT NULL,
  road_code       text          NOT NULL,
  section_code    text          NOT NULL,
  raw_ref         text          NOT NULL
);
SQL
  else
    # 列序：8 字节（event_id/event_time/raw_ref_id）→ 4 字节（date/经纬度/facility）
    #       → 2 字节（8 个 smallint）→ varlena（bytea 17 B、uuid 16 B）
    cat <<SQL
CREATE TABLE $schema.fact_capture (
  event_id        bigint        NOT NULL,
  event_time      timestamptz   NOT NULL,
  raw_ref_id      bigint        NOT NULL,
  business_date   date          NOT NULL,
  longitude       integer,
  latitude        integer,
  facility_id     integer       NOT NULL,
  speed_kph       smallint      NOT NULL,
  plate_color     smallint      NOT NULL,
  vehicle_type    smallint      NOT NULL,
  lane_code       smallint      NOT NULL,
  quality_flags   smallint,
  org_code        smallint      NOT NULL,
  road_code       smallint      NOT NULL,
  section_code    smallint      NOT NULL,
  plate_key       bytea         NOT NULL,
  media_id        uuid
);
SQL
  fi
}

index_ddl() {
  local schema="$1" mode="$2" kind="$3"
  if [[ "$kind" == "pk" ]]; then
    echo "ALTER TABLE $schema.fact_capture ADD CONSTRAINT ${schema}_fact_capture_pkey PRIMARY KEY (event_id);"
    return
  fi
  cat <<SQL
CREATE UNIQUE INDEX idx_${schema}_event_id      ON $schema.fact_capture (event_id);
CREATE INDEX        idx_${schema}_date_facility ON $schema.fact_capture (business_date, facility_id);
CREATE INDEX        idx_${schema}_plate_date    ON $schema.fact_capture (plate_key, business_date);
CREATE INDEX        idx_${schema}_facility_time ON $schema.fact_capture (facility_id, event_time);
SQL
}

# 雪花表达式：造数与 Q3 点查必须共用（与 29 号同一条：2026-11-01 起，41+10+12 位）
snowflake_expr() {
  local g="$1"
  local ms="(1793462400000 + ((${g})::bigint * ${SPAN_SEC} * 1000) / ${ROWS} - 1704067200000)"
  printf '%s' "((((${ms}) << 22) | (1::bigint << 12) | (((${g})::bigint) % 4096))::bigint)"
}

gen_sql() {
  local mode="$1" id_expr
  id_expr=$(snowflake_expr "g")
  if [[ "$mode" == "legacy" ]]; then
    cat <<SQL
COPY (
  SELECT
    $id_expr                                                      AS event_id,
    TIMESTAMPTZ '2026-11-01 00:00:00+08'
      + ((g::bigint * $SPAN_SEC) / $ROWS) * INTERVAL '1 second'    AS event_time,
    (DATE '2026-11-01' + ((((g::bigint * $SPAN_SEC) / $ROWS) / 86400)::int)) AS business_date,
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
  else
    # 逐列对应 legacy 的同一条生成式，只做「语义等价的紧凑编码」：
    #   facility_id  'G000123'        → 428 个字典码（int）
    #   plate_key    32 字符 md5 hex  → 16 字节原始摘要
    #   vehicle_type '01'..'12'       → smallint
    #   lane_code    '00'..'07'       → smallint
    #   speed_kph    60.00..119.00    → 0.01 km/h 定点 smallint（6000..11900）
    #   media_id     26 字符 ULID     → 128 位 uuid
    #   longitude    113.000000..     → 1e-6 度定点 int（113000000..）
    #   latitude     23.000000..      → 1e-6 度定点 int（23000000..）
    #   quality_flags '{OK}'/'{OK,DEGRADED}' → 位图 1 / 3
    #   org/road/section_code 编码    → smallint 序号
    #   raw_ref      'bronze://device-raw-data/3/<g>' → 序号 g（前缀是常量，可外置）
    cat <<SQL
COPY (
  SELECT
    $id_expr                                                      AS event_id,
    TIMESTAMPTZ '2026-11-01 00:00:00+08'
      + ((g::bigint * $SPAN_SEC) / $ROWS) * INTERVAL '1 second'    AS event_time,
    g::bigint                                                     AS raw_ref_id,
    (DATE '2026-11-01' + ((((g::bigint * $SPAN_SEC) / $ROWS) / 86400)::int)) AS business_date,
    (113000000 + (g % 100000))::integer                           AS longitude,
    (23000000  + (g % 100000))::integer                           AS latitude,
    ((g::bigint * 7919) % 428)::integer                           AS facility_id,
    ((60 + (g % 60)) * 100)::smallint                             AS speed_kph,
    ((g % 6))::smallint                                           AS plate_color,
    ((g::bigint * 31) % 12)::smallint                             AS vehicle_type,
    ((g::bigint * 17) % 8)::smallint                              AS lane_code,
    (CASE WHEN g % 97 = 0 THEN 3 ELSE 1 END)::smallint            AS quality_flags,
    ((g::bigint * 13) % 37)::smallint                             AS org_code,
    ((g::bigint * 29) % 97)::smallint                             AS road_code,
    ((g::bigint * 41) % 211)::smallint                            AS section_code,
    decode(md5(g::text), 'hex')                                   AS plate_key,
    md5('m' || g::text)::uuid                                     AS media_id
  FROM generate_series(1, $ROWS) g
) TO '$DATA_FILE' WITH (FORMAT binary)
SQL
  fi
}

# ---------------------------------------------------------------------------
# 1. 预检
# ---------------------------------------------------------------------------
say "== 表结构字段设计 A/B：schema=$SCHEMA_MODE indexes=$INDEX_MODE rows=$ROWS =="
say "started_at=$(date -Is)"
docker exec "$CONTAINER" true 2>/dev/null || { say "FATAL: 容器 $CONTAINER 不可用"; exit 1; }
"${PSQL[@]}" -Atc "SELECT version(); SELECT current_setting('shared_buffers'), current_setting('maintenance_work_mem'), current_setting('max_parallel_maintenance_workers'), current_setting('work_mem'), current_setting('max_wal_size');" 2>&1 | tee -a "$LOG"

# ---------------------------------------------------------------------------
# 2. 造数（只做一次，不计入写入窗口）
# ---------------------------------------------------------------------------
if [[ "$QUERIES_ONLY" != "1" && "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null || echo 0)" == "0" ]]; then
  say "-- 生成数据文件（不计入写入吞吐）"
  g0=$(date +%s.%N)
  if ! "${PSQL[@]}" -c "$(gen_sql "$SCHEMA_MODE")" 2>&1 | tee -a "$LOG"; then
    docker exec "$CONTAINER" rm -f "$DATA_FILE" 2>/dev/null || true
    say "FATAL: 造数失败，已删除半截文件 $DATA_FILE"
    exit 1
  fi
  g1=$(date +%s.%N)
  gsec=$(echo "$g1 - $g0" | bc)
  gsize=$(require_num "数据文件大小" "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null)")
  say "-- 造数 $(printf '%.1f' "$gsec")s，文件 $((gsize / 1024 / 1024)) MiB"
  echo "$SCHEMA_MODE,$INDEX_MODE,$ROWS,$gsec,$gsize" >>"$OUT_DIR/gen-$ROWS-$SUFFIX.csv"
else
  say "-- 数据文件已存在，跳过造数（$DATA_FILE）"
fi

# ---------------------------------------------------------------------------
# 3. 建表 → 无索引预热（建索引用）→ 建索引 → TRUNCATE → 带索引写入
# ---------------------------------------------------------------------------
size_of() { "${PSQL[@]}" -Atc "$1"; }

if [[ "$QUERIES_ONLY" != "1" ]]; then
  say "-- 建表 $SCHEMA"
  "${PSQL[@]}" -c "$(ddl "$SCHEMA" "$SCHEMA_MODE")" >>"$LOG" 2>&1
  "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

  say "-- 预热灌数（无索引，供建索引；不计入写入口径）"
  p0=$(date +%s.%N)
  "${PSQL[@]}" -c "COPY $SCHEMA.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
  p1=$(date +%s.%N)
  psec=$(echo "$p1 - $p0" | bc)
  prps=$(echo "scale=0; $ROWS / $psec" | bc)
  say "-- 预热灌数 $(printf '%.3f' "$psec")s  ${prps} 行/s"
  echo "$SCHEMA_MODE,$INDEX_MODE,$psec,$prps" >>"$PWCSV"

  idx_sql=$(index_ddl "$SCHEMA" "$SCHEMA_MODE" "$INDEX_MODE")
  want=$(printf '%s\n' "$idx_sql" | grep -cE '^(CREATE|ALTER TABLE)')
  it0=$(date +%s.%N)
  if ! "${PSQL[@]}" -c "$idx_sql" >>"$LOG" 2>&1; then
    say "FATAL: 索引创建失败（期望 $want 个），见 $LOG"
    exit 1
  fi
  it1=$(date +%s.%N)
  idx_sec=$(echo "$it1 - $it0" | bc)
  got=$(require_num "索引数量" "$(size_of "SELECT count(*) FROM pg_index WHERE indrelid = '$SCHEMA.fact_capture'::regclass")")
  if [[ "$got" != "$want" ]]; then
    say "FATAL: 索引数量不符：期望 $want 实际 $got"
    exit 1
  fi
  say "-- 索引构建 $(printf '%.3f' "$idx_sec")s（$want 个）"
  echo "schema,index_mode,index_name,bytes" >"$IXCSV"
  "${PSQL[@]}" -Atc "
    SELECT '$SCHEMA_MODE' || ',' || '$INDEX_MODE' || ',' || c.relname || ',' || pg_relation_size(i.indexrelid)
    FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
    WHERE i.indrelid = '$SCHEMA.fact_capture'::regclass ORDER BY pg_relation_size(i.indexrelid) DESC" 2>/dev/null >>"$IXCSV"
  awk -F, 'NR>1 {printf "  %-34s %8.1f MiB\n", $3, $4/1048576}' "$IXCSV" | tee -a "$LOG"

  for rep in $(seq 1 "$REPS"); do
    "${PSQL[@]}" -c "TRUNCATE $SCHEMA.fact_capture" >>"$LOG" 2>&1
    "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1
    lsn0=$("${PSQL[@]}" -Atc "SELECT pg_current_wal_lsn()" 2>&1)
    t0=$(date +%s.%N)
    "${PSQL[@]}" -c "COPY $SCHEMA.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
    t1=$(date +%s.%N)
    sec=$(echo "$t1 - $t0" | bc)
    rps=$(echo "scale=0; $ROWS / $sec" | bc)
    heap=$(require_num "heap 体积" "$(size_of "SELECT pg_relation_size('$SCHEMA.fact_capture')")")
    idxb=$(require_num "索引体积" "$(size_of "SELECT coalesce(sum(pg_relation_size(indexrelid)),0) FROM pg_index WHERE indrelid='$SCHEMA.fact_capture'::regclass")")
    total=$(require_num "总大小" "$(size_of "SELECT pg_total_relation_size('$SCHEMA.fact_capture')")")
    bpr=$(echo "scale=1; $total / $ROWS" | bc)
    wal=$(require_num "WAL" "$(size_of "SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '$lsn0'::pg_lsn)::bigint")")
    say "-- [$SCHEMA_MODE/$INDEX_MODE r$rep] $(printf '%.3f' "$sec")s  ${rps} 行/s  heap $((heap/1024/1024)) MiB  idx $((idxb/1024/1024)) MiB  total $((total/1024/1024)) MiB  ${bpr} B/行  WAL $((wal/1024/1024)) MiB"
    echo "$ROWS,$SCHEMA_MODE,$INDEX_MODE,$rep,$sec,$rps,$heap,$idxb,$total,$bpr,$wal" >>"$CSV"
  done
fi

# ---------------------------------------------------------------------------
# 4. 查询（Q3 点查恒跑；4 索引时加 Q1/Q2）
# ---------------------------------------------------------------------------
if [[ "$SKIP_QUERIES" == "1" ]]; then
  say "-- 已指定 --skip-queries：跳过查询"
  say "finished_at=$(date -Is)"
  exit 0
fi

"${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1
echo "schema,index_mode,query,pass,seconds" >"$QCSV"

query() {
  local label="$1" sql="$2" pass ms sec out
  for pass in 1 2; do
    out=$(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -X -q 2>&1 <<SQL
\timing on
SET max_parallel_workers_per_gather = 4;
$sql;
SQL
)
    ms=$(echo "$out" | grep -oE 'Time: [0-9.]+ ms' | tail -1 | grep -oE '[0-9.]+')
    if [[ -z "$ms" ]]; then
      say "  [$label#$pass] 取时间失败：$(echo "$out" | tail -2)"
      continue
    fi
    sec=$(echo "scale=4; $ms / 1000" | bc)
    say "  [$label#$pass] $(printf '%.4f' "$sec")s"
    echo "$SCHEMA_MODE,$INDEX_MODE,$label,$pass,$sec" >>"$QCSV"
  done
}

POINT_ID=$(snowflake_expr "$((ROWS / 2))")
if [[ "$INDEX_MODE" == "4" ]]; then
  Q1_DATE=$("${PSQL[@]}" -Atc "SELECT business_date FROM $SCHEMA.fact_capture GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1" 2>&1)
  Q1_DATE=$(require_num "Q1 日期" "$(echo "$Q1_DATE" | tr -d '-')")
  Q1_DATE="${Q1_DATE:0:4}-${Q1_DATE:4:2}-${Q1_DATE:6:2}"
  say "-- Q1 日期=$Q1_DATE"
  query "agg_1d" "SELECT facility_id, count(*), sum(speed_kph) FROM $SCHEMA.fact_capture WHERE business_date = DATE '$Q1_DATE' GROUP BY 1"
  query "count_distinct" "SELECT count(DISTINCT plate_key) FROM $SCHEMA.fact_capture WHERE business_date BETWEEN DATE '2026-11-01' AND DATE '2026-11-07'"
fi
query "point" "SELECT event_id, speed_kph FROM $SCHEMA.fact_capture WHERE event_id = $POINT_ID"

# 行数校验 + 执行计划
say "-- 行数校验: $("${PSQL[@]}" -Atc "SELECT count(*) FROM $SCHEMA.fact_capture" 2>&1)"
{
  if [[ "$INDEX_MODE" == "4" ]]; then
    echo "### $SCHEMA_MODE Q1 (agg_1d, date=$Q1_DATE)"
    "${PSQL[@]}" -c "EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT facility_id, count(*), sum(speed_kph) FROM $SCHEMA.fact_capture WHERE business_date = DATE '$Q1_DATE' GROUP BY 1;" 2>&1
  fi
  echo "### $SCHEMA_MODE Q3 (point)"
  "${PSQL[@]}" -c "EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT event_id, speed_kph FROM $SCHEMA.fact_capture WHERE event_id = $POINT_ID;" 2>&1
} >"$EXPLAIN" 2>&1
say "执行计划: $EXPLAIN"
say "finished_at=$(date -Is)"
