#!/usr/bin/env bash
# ============================================================================
# 造数吞吐基准套件（可复用）
#
# 目的：在同一台机器、同一份数据规模下，量化「压缩算法 / 分批提交 / 并行度 / 是否落库」
#      对造数吞吐与存储体积的影响，输出可直接贴进报告的 CSV 与 Markdown 表格。
#
# 用法：
#   ./scripts/bulk-bench.sh                 # 跑默认矩阵
#   ./scripts/bulk-bench.sh --rows 3000000  # 自定义单表行数
#   ./scripts/bulk-bench.sh --dry           # 只跑「仅生成」基线
#
# 环境变量：
#   JDBC_URL / JDBC_USER / JDBC_PASSWORD / BENCH_SCHEMA / JAR
#
# 安全约定（重要）：
#   本脚本**只操作独立 schema**（默认 bulk_bench），表结构从正式表 LIKE 复制，
#   绝不 TRUNCATE jl_data01 下的正式数据。早期版本直接 TRUNCATE 正式表，
#   在有 2 亿行门架的库上等同于一条命令清库，已移除该行为。
#
# 设计要点：
#   1) 每轮先 TRUNCATE 基准 schema（不是正式表），避免上一轮数据影响体积测量；
#   2) 计时只统计造数进程，不含 shell 与连接建立；
#   3) 同时记录「端到端吞吐」（生成+写库）与「纯生成吞吐」（--dry-run），
#      两者之差即写入侧耗时，用于判断瓶颈在 CPU 还是 DB；
#   4) --skip-analyze：ANALYZE 大 text[] 表可能耗时数十秒，会把吞吐算低。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JDBC_URL="${JDBC_URL:-jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01}"
JDBC_USER="${JDBC_USER:-gaussdb}"
JDBC_PASSWORD="${JDBC_PASSWORD:-gaussdb}"
SRC_SCHEMA="${SRC_SCHEMA:-jl_data01}"
BENCH_SCHEMA="${BENCH_SCHEMA:-bulk_bench}"
JAVA_BIN="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/bench}"

TABLES=(
  ods_rt_szdn_snapshot_flow_addcode
  ods_rt_szdn_snapshot_flow_provcapture_addcode
  ods_rt_szdn_snapshot_flow_stationcapture_addcode
  ods_lwzxsfsj_fee_records_01
  ods_lwzxsfsj_fee_station_enter_01
  ods_lwzxsfsj_fee_station_exit_01
  ods_szdn_province_border_vehicle_weight_newstructure
  ods_cxzt_fwqclls
  zdata_trail_fitting
)

GANTRY_ROWS=3000000
SIDE_ROWS=200000
THREADS=4
DRY_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rows)    GANTRY_ROWS="$2"; shift 2 ;;
    --side)    SIDE_ROWS="$2"; shift 2 ;;
    --threads) THREADS="$2"; shift 2 ;;
    --dry)     DRY_ONLY=1; shift ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
done

mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
CSV="$OUT_DIR/bulk-bench-$STAMP.csv"
echo "case,compression,commit_rows,threads,target_rows,seconds,rows_per_sec,gantry_bytes,bytes_per_row" > "$CSV"

psql_q() { PGPASSWORD="$JDBC_PASSWORD" psql -h 127.0.0.1 -U "$JDBC_USER" -d ruoyi -tAc "$1" 2>/dev/null; }

# 基准 schema：结构从正式表复制，数据独立，绝不触碰正式数据
init_bench_schema() {
  psql_q "CREATE SCHEMA IF NOT EXISTS $BENCH_SCHEMA;" >/dev/null
  local t src
  for t in "${TABLES[@]}"; do
    # 优先用冷热分区改造后的历史分区（列存，结构与主表一致），否则退回主表
    if [[ -n "$(psql_q "SELECT to_regclass('$SRC_SCHEMA.${t}_p_hist')")" ]]; then
      src="${t}_p_hist"
    else
      src="$t"
    fi
    psql_q "CREATE TABLE IF NOT EXISTS $BENCH_SCHEMA.$t (LIKE $SRC_SCHEMA.$src INCLUDING DEFAULTS);" >/dev/null
  done
}

truncate_bench() {
  local list="" t
  for t in "${TABLES[@]}"; do
    [[ -n "$(psql_q "SELECT to_regclass('$BENCH_SCHEMA.$t')")" ]] || continue
    list="${list:+$list, }$BENCH_SCHEMA.$t"
  done
  [[ -z "$list" ]] && return
  psql_q "TRUNCATE $list CASCADE;" >/dev/null
}

gantry_bytes() {
  psql_q "SELECT COALESCE(pg_total_relation_size('$BENCH_SCHEMA.ods_rt_szdn_snapshot_flow_addcode'::regclass),0);"
}

run_case() {
  local name="$1" compression="$2" commit_rows="$3" dry="$4"
  truncate_bench

  local args=(
    "$JAVA_BIN" -Xms1g -Xmx2g -Dfile.encoding=UTF-8 -jar "$JAR"
    --mode=bulk
    --jdbc-url="$JDBC_URL" --jdbc-user="$JDBC_USER" --jdbc-password="$JDBC_PASSWORD"
    --schema="$BENCH_SCHEMA"
    --rows="$SIDE_ROWS"
    --table-rows="gantry=$GANTRY_ROWS,fee=$SIDE_ROWS,trail=$SIDE_ROWS,enter=$SIDE_ROWS,exit=$SIDE_ROWS,prov=$SIDE_ROWS,station=$SIDE_ROWS,weight=$SIDE_ROWS,service=$SIDE_ROWS"
    --threads="$THREADS" --days=90 --seed-trails=false
    --skip-analyze=true
  )
  [[ -n "$compression" ]] && args+=("--columnar-compression=$compression")
  [[ "$commit_rows" != "0" ]] && args+=("--commit-rows=$commit_rows")
  [[ "$dry" == "1" ]] && args+=("--dry-run=true")

  local t0 t1 secs rows_per_sec bytes bpr
  t0=$(date +%s%N)
  "${args[@]}" > "$OUT_DIR/$STAMP-$name.log" 2>&1
  local rc=$?
  t1=$(date +%s%N)
  secs=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f",(b-a)/1e9}')

  if [[ $rc -ne 0 ]]; then
    echo "  [$name] 失败（rc=$rc），见 $OUT_DIR/$STAMP-$name.log" >&2
    echo "$name,$compression,$commit_rows,$THREADS,$GANTRY_ROWS,FAILED,,,," >> "$CSV"
    return
  fi

  rows_per_sec=$(awk -v r="$GANTRY_ROWS" -v s="$secs" 'BEGIN{printf "%.0f", r/s}')
  bytes=$(gantry_bytes)
  bpr=$(awk -v b="${bytes:-0}" -v r="$GANTRY_ROWS" 'BEGIN{printf "%.1f", (r>0? b/r : 0)}')
  printf '  %-22s %8ss  %9s 行/s  %6s B/行\n' "$name" "$secs" "$rows_per_sec" "$bpr"
  echo "$name,$compression,$commit_rows,$THREADS,$GANTRY_ROWS,$secs,$rows_per_sec,$bytes,$bpr" >> "$CSV"
}

# cgroup v1 / v2 双栈读取：不同内核/容器运行时挂载点不同，只读一边会打出空值
cpu_quota() {
  if [[ -r /sys/fs/cgroup/cpu.max ]]; then
    awk '{print ($1=="max" ? "不限" : $1/$2" 核")}' /sys/fs/cgroup/cpu.max
  elif [[ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ]]; then
    awk -v q="$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us)" \
        -v p="$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null || echo 100000)" \
        'BEGIN{printf (q<0 ? "不限" : "%.1f 核"), q/p}'
  else
    echo "N/A"
  fi
}
mem_limit() {
  if [[ -r /sys/fs/cgroup/memory.max ]]; then
    awk '{print ($1=="max" ? "不限" : $1/1073741824" GiB")}' /sys/fs/cgroup/memory.max
  elif [[ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]]; then
    awk -v b="$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes)" \
        'BEGIN{printf "%.1f GiB", b/1073741824}'
  else
    echo "N/A"
  fi
}

echo "== 环境 =="
echo "nproc     : $(nproc)"
echo "cgroup CPU: $(cpu_quota)"
echo "cgroup MEM: $(mem_limit)"
echo "磁盘可用 : $(df -h / | awk 'NR==2{print $4}')"
echo "基准 schema: $BENCH_SCHEMA（结构复制自 $SRC_SCHEMA，不触碰正式数据）"
echo "目标行数 : gantry=$GANTRY_ROWS, 其他表各 $SIDE_ROWS, threads=$THREADS"
echo

init_bench_schema || { echo "基准 schema 初始化失败"; exit 1; }

if [[ $DRY_ONLY -eq 1 ]]; then
  echo "== 仅生成（不写库） =="
  run_case "generate-only" "" "0" "1"
else
  echo "== 生成端上限 =="
  run_case "generate-only" "" "0" "1"

  echo "== 压缩算法对比（分批 100 万行提交） =="
  run_case "lz4-commit-1m"  "lz4"  "1000000" "0"
  run_case "zstd-commit-1m" "zstd" "1000000" "0"
  run_case "none-commit-1m" "none" "1000000" "0"

  echo "== 分批提交开销（lz4） =="
  run_case "lz4-single-tx" "lz4" "0" "0"
fi

echo
echo "== 结果 =="
cat "$CSV"
echo
echo "CSV: $CSV"
echo "提示：确认结果后可 DROP SCHEMA $BENCH_SCHEMA CASCADE 清理基准数据。"
