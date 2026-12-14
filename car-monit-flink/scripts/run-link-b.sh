#!/usr/bin/env bash
# ============================================================================
# 链路 B：模拟器 bulk 直写 PG 18.7 + Citus 14.2 columnar（上亿数据验证）
#
# 与链路 A 的关系：
#   链路 A 验证「设备接入」—— MQTT → broker → bridge → Kafka，走的是真实消息通道。
#   链路 B 验证「容量」—— 绕开消息通道，用模拟器 bulk 模式直接 COPY 进列存，
#   回答的是「这套存储能不能装下上亿条、装下要多大、写多快」。
#
#   两条链路共用同一套表结构（jl_data01 的 8 张 ods 流水表）与同一个模拟器 jar，
#   所以链路 B 的写入口径与既有 IoTDA 链路的落库口径一致，只是不走 Kafka。
#
# 为什么绕开 IoTDA：免费单元 10 TPS / 10,000 条/天，1 亿条按日限要 10,000 天，
#   按 TPS 限也要 115.7 天，量级不匹配（见 docs/flink/26）。
#
# 用法：
#   bash scripts/run-link-b.sh                      # 默认门架 1 亿 + 其余 7 表各 1000 万（合计 1.7 亿）
#   bash scripts/run-link-b.sh --table-rows=gantry=5000000,fee=1000000   # 只指定部分表
#   bash scripts/run-link-b.sh --rows=12500000      # 每表 1250 万 = 合计 1 亿（注意是「每表」）
#   bash scripts/run-link-b.sh --threads=4          # 4 线程
#   bash scripts/run-link-b.sh --skip-init          # 表已建好，只跑造数
#   bash scripts/run-link-b.sh --keep-pg            # 结束后不删容器
#   bash scripts/run-link-b.sh --dry-run            # 只校验环境与建表，不灌数
#   bash scripts/run-link-b.sh --verify-only --elapsed=1768   # 不灌数，按现有数据重算汇总
#
# 统计口径（踩过坑）：
#   行数一律用逐表 count(*)。citus 14.2 的列存表在 pg_stat_user_tables.n_live_tup
#   里会把行数虚报几十倍（1 亿行的门架表报成 43 亿），拿它算吞吐会得出
#   「47 亿行 / 7 B 每行」这种荒谬结论。
#
# 行数语义（踩过坑，务必看清）：
#   --rows=N 是**每张表** N 行，8 张表合计 8N。上一轮误传 --rows=100000000，
#   实际要写 8 亿行，把 D: 盘写满 → COPY 抛 SIGBUS → WSL 的 ext4 损坏。
#   要「总行数」请用 --table-rows 逐表指定。
#
# 依赖：
#   - docker（起 PG18 容器）
#   - 镜像 car-monit/pg18-citus:14.2 已构建（见 car-monit-lakehouse/scripts/Dockerfile.pg18-citus）
#   - 模拟器 shaded jar 已构建：见 §构建
#
# 构建（jar 不入库，需现场构建）：
#   mvn -pl flink-trail-simulator -am -DskipTests package
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLINK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$FLINK_DIR/.." && pwd)"
EVIDENCE_DIR="${EVIDENCE_DIR:-$REPO_DIR/docs/flink/evidence/$(date +%Y%m%d)-mqtt-link}"

JAR_SIM="${JAR_SIM:-$FLINK_DIR/flink-trail-simulator/target/flink-trail-simulator-1.0.0-shaded.jar}"
JAVA_BIN="${JAVA_BIN:-java}"

PG_CONTAINER="${PG_CONTAINER:-cmt-pg18}"
PG_IMAGE="${PG_IMAGE:-car-monit/pg18-citus:14.2}"
PG_PORT="${PG_PORT:-5433}"          # openGauss 已占 5432，host 网络下必须错开
PG_DB="${PG_DB:-traffic}"
PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:-pg-test-2026}"
PG_DATA_DIR="${PG_DATA_DIR:-/srv/pg18/data}"
PG_SCHEMA="${PG_SCHEMA:-jl_data01}"

ROWS=0                              # >0 时表示「每张表」的行数（模拟器原生语义）
# 默认按历史口径：门架 1 亿 + 其余 7 表各 1000 万 = 1.7 亿行。
# 注意 --rows=N 是「每表 N 行」，8 张表就是 8N —— 上一轮误传 --rows=1e8
# 变成 8 亿行，直接把 D: 盘写满、WSL 崩掉（见 docs/flink/26 §5）。
TABLE_ROWS="${TABLE_ROWS:-gantry=100000000,fee=10000000,prov=10000000,station=10000000,enter=10000000,exit=10000000,weight=10000000,service=10000000}"
THREADS=2
COMMIT_ROWS=500000
COMPRESSION="${COMPRESSION:-lz4}"   # citus columnar: none|pglz|lz4|zstd
SKIP_INIT=0
KEEP_PG=0
DRY_RUN=0
VERIFY_ONLY=0
ELAPSED_OVERRIDE=""

for arg in "$@"; do
  case "$arg" in
    --rows=*)         ROWS="${arg#*=}"; TABLE_ROWS="" ;;   # 显式按表均分时以 --rows 为准
    --table-rows=*)   TABLE_ROWS="${arg#*=}"; ROWS=0 ;;
    --threads=*)      THREADS="${arg#*=}" ;;
    --commit-rows=*)  COMMIT_ROWS="${arg#*=}" ;;
    --compression=*)  COMPRESSION="${arg#*=}" ;;
    --skip-init)      SKIP_INIT=1 ;;
    --keep-pg)        KEEP_PG=1 ;;
    --dry-run)        DRY_RUN=1 ;;
    --verify-only)    VERIFY_ONLY=1; SKIP_INIT=1 ;;
    --elapsed=*)      ELAPSED_OVERRIDE="${arg#*=}" ;;
    -h|--help)        sed -n '2,44p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

# 预估总行数（--table-rows 的 8 个分量求和；--rows 模式则是 8×N）
if [[ -n "$TABLE_ROWS" ]]; then
  TARGET_TOTAL=$(awk -F',' '{s=0; for(i=1;i<=NF;i++){split($i,a,"="); s+=a[2]}} END{printf "%d", s}' <<< "$TABLE_ROWS")
else
  TARGET_TOTAL=$((ROWS * 8))
fi

log() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
die() { echo "FATAL: $*" >&2; exit 1; }

# 本项目 maven.compiler.release=17，而 WSL 默认 java 是 BiSheng 1.8。
# 直接跑会报 UnsupportedClassVersionError，所以先按版本号挑，而不是假定 PATH 正确。
pick_java() {
  local cand="$1" v found
  if command -v "$cand" >/dev/null 2>&1; then
    v=$("$cand" -version 2>&1 | head -1 | sed -n 's/.*version "\([0-9][0-9]*\).*/\1/p')
    if [[ -n "$v" && "$v" -ge 17 ]]; then echo "$cand"; return 0; fi
  fi
  for found in /usr/lib/jvm/java-17*/bin/java /usr/lib/jvm/*-17*/bin/java; do
    [[ -x "$found" ]] && { echo "$found"; return 0; }
  done
  return 1
}
JAVA_BIN=$(pick_java "$JAVA_BIN") \
  || die "找不到 JDK 17+（项目 release=17）。当前 java: $("$JAVA_BIN" -version 2>&1 | head -1)
  安装: sudo dnf install -y java-17-openjdk-headless"

mkdir -p "$EVIDENCE_DIR"
SUMMARY="$EVIDENCE_DIR/link-b-summary.txt"

# 8 张流水表：与 StateType 枚举一一对应，链路 A 落 Kafka 的信封最终也进这些表
TABLES=(
  ods_szdn_province_border_vehicle_weight_newstructure
  ods_rt_szdn_snapshot_flow_addcode
  ods_rt_szdn_snapshot_flow_provcapture_addcode
  ods_cxzt_fwqclls
  ods_rt_szdn_snapshot_flow_stationcapture_addcode
  ods_lwzxsfsj_fee_records_01
  ods_lwzxsfsj_fee_station_enter_01
  ods_lwzxsfsj_fee_station_exit_01
)

psql_db() {
  # -i 必须带：否则 heredoc 从 /dev/null 读到 EOF 直接 exit 0，
  # 脚本"成功"但库里一个对象都没建（docs/flink/25 §2.1 坑 3）
  docker exec -i "$PG_CONTAINER" psql -v ON_ERROR_STOP=1 \
    -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" "$@"
}

psql_val() {
  docker exec -i "$PG_CONTAINER" psql -tAX -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" -c "$1" 2>/dev/null \
    | tr -d '[:space:]'
}

count_rows() {
  # 必须逐表 count(*)：citus 14.2 的列存表在 pg_stat_user_tables.n_live_tup 里
  # 会把行数虚报十几倍到几十倍（实测 1 亿行的门架表报成 43 亿），拿它算吞吐
  # 会得出「4,709,604,000 行、7 B/行」这种荒谬结论。列存 count(*) 走元数据，很快。
  local t c total=0
  for t in "${TABLES[@]}"; do
    c=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.$t;")
    [[ -n "$c" ]] || c=0
    total=$((total + c))
  done
  echo "$total"
}

count_bytes() {
  local t b total=0
  for t in "${TABLES[@]}"; do
    b=$(psql_val "SELECT pg_total_relation_size('$PG_SCHEMA.$t');")
    [[ -n "$b" ]] || b=0
    total=$((total + b))
  done
  echo "$total"
}

# ---------------------------------------------------------------- 前置检查
log "0. 前置检查"

[[ -f "$JAR_SIM" ]] || die "模拟器 jar 不存在: $JAR_SIM
  构建: cd $FLINK_DIR && mvn -pl flink-trail-simulator -am -DskipTests package"

"$JAVA_BIN" -version 2>&1 | head -1

command -v docker >/dev/null 2>&1 || die "docker 不可用"
docker info >/dev/null 2>&1 || die "docker daemon 不可用"

docker image inspect "$PG_IMAGE" >/dev/null 2>&1 \
  || die "镜像不存在: $PG_IMAGE
  构建: cd $REPO_DIR/car-monit-lakehouse && docker build -f scripts/Dockerfile.pg18-citus -t $PG_IMAGE ."
echo "镜像: $PG_IMAGE OK"

# 数据目录首次运行时还不存在，df 会失败；set -e + pipefail 下必须显式吞掉非零
AVAIL_GB=$(df -BG --output=avail "$(dirname "$PG_DATA_DIR")" 2>/dev/null | tail -1 | tr -dc '0-9' || true)
[[ -n "$AVAIL_GB" ]] || AVAIL_GB=$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc '0-9' || true)
[[ -n "$AVAIL_GB" ]] || AVAIL_GB=0
echo "PG 数据目录剩余: ${AVAIL_GB} GB"
if [[ "$AVAIL_GB" -lt 25 ]]; then
  die "剩余磁盘 ${AVAIL_GB} GB，1.7 亿行列存（含 WAL 与索引重建）建议 ≥ 25 GB。
  磁盘写满会让 COPY 抛 SIGBUS 并可能损坏 WSL 的 ext4（本轮已发生过一次）"
fi

# ---------------------------------------------------------------- 起 PG
log "1. 启动 PG 18.7 + Citus 14.2 columnar"

if docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
  echo "容器 $PG_CONTAINER 已在运行，复用"
else
  docker rm -f "$PG_CONTAINER" >/dev/null 2>&1 || true
  mkdir -p "$PG_DATA_DIR"
  docker run -d --name "$PG_CONTAINER" --network host --restart unless-stopped \
    -e "POSTGRES_PASSWORD=$PG_PASSWORD" -e "POSTGRES_DB=$PG_DB" \
    -e "PGPORT=$PG_PORT" -e "PGDATA=/var/lib/postgresql/data/pgdata" \
    -v "$PG_DATA_DIR:/var/lib/postgresql/data" \
    "$PG_IMAGE" postgres \
      -c shared_preload_libraries=citus \
      -c shared_buffers=2GB \
      -c work_mem=32MB \
      -c maintenance_work_mem=512MB \
      -c max_wal_size=8GB \
      -c checkpoint_timeout=10min \
      -c max_parallel_workers_per_gather=4 \
      -c fsync=on -c synchronous_commit=on -c full_page_writes=on \
    >/dev/null
fi

# 等就绪（最多 90 秒）
READY=0
for i in $(seq 1 45); do
  if docker exec "$PG_CONTAINER" pg_isready -h 127.0.0.1 -p "$PG_PORT" -U "$PG_USER" >/dev/null 2>&1; then
    READY=1; break
  fi
  sleep 2
done
[[ "$READY" == "1" ]] || { docker logs --tail 40 "$PG_CONTAINER" >&2; die "PG 90 秒内未就绪"; }

psql_db -c "SELECT version();" | sed -n '3p'

# ---------------------------------------------------------------- 扩展
log "2. 扩展与能力探测"
psql_db <<'SQL'
CREATE EXTENSION IF NOT EXISTS citus;
CREATE EXTENSION IF NOT EXISTS citus_columnar;
SQL
psql_db -c "SELECT extname, extversion FROM pg_extension WHERE extname LIKE 'citus%';"
COLUMNAR_AM=$(psql_val "SELECT count(*) FROM pg_am WHERE amname='columnar';")
[[ "$COLUMNAR_AM" == "1" ]] || die "pg_am 里没有 columnar 访问方法 —— 镜像里 citus_columnar 没装上"
echo "columnar 访问方法: 可用"

# ---------------------------------------------------------------- 建表
if [[ "$SKIP_INIT" == "0" ]]; then
  log "3. 建表（01-base-tables.sql + 02-trail-tables.sql）"
  psql_db < "$FLINK_DIR/deploy/sql/01-base-tables.sql" > "$EVIDENCE_DIR/link-b-ddl.log" 2>&1
  echo "01-base-tables.sql: OK"
  psql_db < "$FLINK_DIR/deploy/sql/02-trail-tables.sql" >> "$EVIDENCE_DIR/link-b-ddl.log" 2>&1
  echo "02-trail-tables.sql: OK（zdata_trail_fitting 保持 heap，--seed-trails 默认关闭）"

  log "3.1 转列存（heap → columnar）"
  for t in "${TABLES[@]}"; do
    # 压缩与 stripe 参数显式落库：ALTER 转换不写 columnar.options，
    # 若不显式 SET，同一张表会因会话 GUC 不同切出不同 stripe（docs/flink/24 §4）
    if psql_db -c "ALTER TABLE $PG_SCHEMA.$t SET ACCESS METHOD columnar;" \
         -c "ALTER TABLE $PG_SCHEMA.$t SET (columnar.compression='$COMPRESSION', columnar.stripe_row_limit=150000, columnar.chunk_group_row_limit=10000);" \
         >/dev/null 2>>"$EVIDENCE_DIR/link-b-ddl.log"; then
      echo "  $t: columnar($COMPRESSION)"
    else
      echo "  $t: 转换失败，见 link-b-ddl.log" >&2
      FAILED_CONVERT=1
    fi
  done
else
  log "3. 跳过建表（--skip-init）"
fi

log "3.2 校验访问方法"
psql_db -c "
SELECT c.relname, am.amname
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_am am ON am.oid = c.relam
 WHERE n.nspname = '$PG_SCHEMA'
   AND c.relname IN ($(printf "'%s'," "${TABLES[@]}" | sed 's/,$//'))
 ORDER BY 1;" | tee "$EVIDENCE_DIR/link-b-access-method.txt"

HEAP_COUNT=$(grep -c '|heap' "$EVIDENCE_DIR/link-b-access-method.txt" 2>/dev/null || true)
HEAP_COUNT=${HEAP_COUNT:-0}

# ---------------------------------------------------------------- 基线
log "4. 记录基线"
BASE_ROWS=$(count_rows)
BASE_BYTES=$(count_bytes)
echo "基线: 行数=$BASE_ROWS 体积=$((BASE_BYTES / 1048576)) MiB"

if [[ "$VERIFY_ONLY" == "1" ]]; then
  # verify-only 关心「库里现在有多少」，不关心「相对上次增量」，因此基线归零
  echo "（--verify-only：基线归零，统计的是库内现有全量）"
  BASE_ROWS=0
  BASE_BYTES=0
fi

if [[ "$DRY_RUN" == "1" ]]; then
  log "DRY-RUN：跳过造数"
  cat > "$SUMMARY" <<EOF
链路 B：模拟器 bulk 直写 PG 18.7 + Citus 14.2 columnar（DRY-RUN）
时间：$(date '+%Y-%m-%d %H:%M:%S %z')
镜像：$PG_IMAGE　端口：$PG_PORT　schema：$PG_SCHEMA
列存访问方法：可用　压缩：$COMPRESSION
heap 表数量：$HEAP_COUNT（应为 0）
基线行数：$BASE_ROWS　基线体积：$((BASE_BYTES / 1048576)) MiB
结论：环境自检通过，未灌数
EOF
  cat "$SUMMARY"
  exit 0
fi

# ---------------------------------------------------------------- 造数
GEN_LOG="$EVIDENCE_DIR/link-b-generate.log"

if [[ "$VERIFY_ONLY" == "1" ]]; then
  # 只按当前库状态重算并重写汇总。用途：上一次跑完后发现统计口径有问题
  # （例如 n_live_tup 虚报），或造数被中断后想补一份准确的汇总。
  log "5. 跳过造数（--verify-only）：按当前库状态重算"
  ELAPSED="${ELAPSED_OVERRIDE:-0}"
  [[ -f "$GEN_LOG" ]] || : > "$GEN_LOG"
else
log "5. bulk 造数：目标总行数=$TARGET_TOTAL threads=$THREADS commitRows=$COMMIT_ROWS"
if [[ -n "$TABLE_ROWS" ]]; then
  echo "按表目标: $TABLE_ROWS"
else
  echo "每表目标: $ROWS 行（8 张表合计 $TARGET_TOTAL 行）"
fi
: > "$GEN_LOG"
START_TS=$(date +%s)

# 行数参数二选一：--table-rows 精确控制，--rows 走每表均分
if [[ -n "$TABLE_ROWS" ]]; then
  ROWS_ARG=(--table-rows="$TABLE_ROWS")
else
  ROWS_ARG=(--rows="$ROWS")
fi

set +e
"$JAVA_BIN" -Xmx3g -Dfile.encoding=UTF-8 -jar "$JAR_SIM" --mode=bulk \
  --jdbc-url="jdbc:postgresql://127.0.0.1:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" \
  --schema="$PG_SCHEMA" \
  "${ROWS_ARG[@]}" --days=90 \
  --threads="$THREADS" --commit-rows="$COMMIT_ROWS" \
  --bulk-index-mode=true --resume=true --skip-analyze=true \
  --columnar-compression="$COMPRESSION" \
  2>&1 | tee -a "$GEN_LOG"
GEN_RC=${PIPESTATUS[0]}
set -e
END_TS=$(date +%s)
ELAPSED=$((END_TS - START_TS))
echo "造数退出码=$GEN_RC 墙钟耗时=${ELAPSED}s"

[[ "$GEN_RC" == "0" ]] || die "造数失败（rc=$GEN_RC），见 $GEN_LOG"
fi

# ---------------------------------------------------------------- 校验
log "6. 校验"

AFTER_ROWS=$(count_rows)
AFTER_BYTES=$(count_bytes)

DELTA_ROWS=$((AFTER_ROWS - BASE_ROWS))
DELTA_BYTES=$((AFTER_BYTES - BASE_BYTES))
DELTA_MIB=$((DELTA_BYTES / 1048576))

echo "行数: $BASE_ROWS → $AFTER_ROWS（+$DELTA_ROWS，目标 $TARGET_TOTAL）"
echo "体积: $((BASE_BYTES / 1048576)) → $((AFTER_BYTES / 1048576)) MiB（+$DELTA_MIB MiB）"

if [[ "$DELTA_ROWS" -gt 0 ]]; then
  BPR=$(awk -v b="$DELTA_BYTES" -v r="$DELTA_ROWS" 'BEGIN{printf "%.1f", b/r}')
  RPS=$(awk -v r="$DELTA_ROWS" -v s="$ELAPSED" 'BEGIN{printf "%.0f", (s>0? r/s : 0)}')
else
  BPR="n/a"; RPS="n/a"
fi
echo "行宽: $BPR B/行　端到端吞吐: $RPS 行/s（含 JVM 启动与索引重建）"

# 从日志里取生成器自报的纯写入吞吐（不含索引重建/ANALYZE），与端到端口径区分
GEN_LINE=$(grep -o '数据写入完成: 总行数=[0-9]*, 写入耗时=[0-9.]*s, 写入吞吐=[0-9]* 行/s' "$GEN_LOG" | tail -1 || true)
[[ -n "$GEN_LINE" ]] && echo "生成器自报: $GEN_LINE"

psql_db -c "
SELECT relname,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total,
       am.amname AS am
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_am am ON am.oid = c.relam
 WHERE n.nspname = '$PG_SCHEMA' AND c.relkind = 'r'
 ORDER BY pg_total_relation_size(c.oid) DESC
 LIMIT 12;" | tee "$EVIDENCE_DIR/link-b-table-sizes.txt"

# ---------------------------------------------------------------- 汇总
RESULT="PASS"
[[ "$DELTA_ROWS" -ge "$TARGET_TOTAL" ]] || { echo "⚠ 实际写入 $DELTA_ROWS 行，少于目标 $TARGET_TOTAL"; RESULT="SHORT"; }
[[ "$HEAP_COUNT" == "0" ]] || { echo "⚠ 有 $HEAP_COUNT 张表仍是 heap"; RESULT="DEGRADED"; }

log "结果"
cat > "$SUMMARY" <<EOF
链路 B：模拟器 bulk 直写 PG 18.7 + Citus 14.2 columnar
时间：$(date '+%Y-%m-%d %H:%M:%S %z')
镜像：$PG_IMAGE　端口：$PG_PORT　schema：$PG_SCHEMA
压缩：$COMPRESSION　stripe_row_limit=150000　chunk_group_row_limit=10000
并行度：$THREADS 线程　commit_rows=$COMMIT_ROWS　bulk_index_mode=true
按表目标：${TABLE_ROWS:-每表 $ROWS 行}
目标总行数：$TARGET_TOTAL　实际新增：$DELTA_ROWS
墙钟耗时：${ELAPSED}s　端到端吞吐：$RPS 行/s
$GEN_LINE
新增体积：$DELTA_MIB MiB　行宽：$BPR B/行
heap 残留表：$HEAP_COUNT（应为 0）
结论：$RESULT
EOF
cat "$SUMMARY"

log "清理"
if [[ "$KEEP_PG" == "0" ]]; then
  echo "保留容器 $PG_CONTAINER（数据在 $PG_DATA_DIR，删容器不删数据）"
  echo "如需彻底重来：docker rm -f $PG_CONTAINER && rm -rf $PG_DATA_DIR"
else
  echo "容器保留（--keep-pg）"
fi

echo
echo "证据目录: $EVIDENCE_DIR"

[[ "$RESULT" == "PASS" ]] || exit 1
