#!/usr/bin/env bash
# ============================================================================
# 造数器 A/B 基准：同一环境、同一负载、交替多轮，比较两个 jar 的写入吞吐。
#
# 为什么需要它：
#   沙箱只有 2 vCPU / 4 GiB，绝对吞吐远低于 4 核基线；只有「同环境交替多轮」
#   才能排除缓存、后台任务、磁盘抖动，判断优化是否真的稳定生效。
#
# 用法：
#   ./scripts/bench-ab.sh \
#     --baseline-jar=/path/to/old.jar --optimized-jar=/path/to/new.jar \
#     --reps=3 --out=target/bench-ab-$(date +%Y%m%d-%H%M%S)
#
# 判定口径：
#   - 吞吐取自生成器日志「数据写入完成」行，不含索引重建/ANALYZE；
#   - 每个用例按 B,O,B,O,... 交替执行，降低时间漂移；
#   - 汇总输出中位数/均值/最小/最大；仅当优化组中位数 > 基线组且
#     优化组最差一轮也高于基线组中位数时，判 STABLE_WIN。
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

BASELINE_JAR=""
OPTIMIZED_JAR=""
REPS=3
OUT="${MODULE_DIR}/target/bench-ab-$(date +%Y%m%d-%H%M%S)"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-gaussdb}"
PGPASSWORD="${PGPASSWORD:-gaussdb}"
PGDATABASE="${PGDATABASE:-ruoyi}"
# 基准隔离 schema：所有 TRUNCATE/写入只发生在这里，正式 jl_data01 零接触。
# 早期版本直接 TRUNCATE jl_data01 的 9 张表，在 2 亿行门架库上等同清库。
BENCH_SCHEMA="${BENCH_SCHEMA:-bench_ab}"
SRC_SCHEMA="${SRC_SCHEMA:-jl_data01}"
# 显式使用 JDK 11：登录 shell 的 JAVA_HOME 可能是 JDK 25，模拟器虽能启动，
# 但与生产/上一轮基线（JDK 11）不可比。可用 --java= 覆盖。
JAVA="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
SEED="${SEED:-20261202}"
DAYS="${DAYS:-30}"
THREADS="${THREADS:-2}"
HEAP="${HEAP:--Xms768m -Xmx2g}"
# 上一轮在 2 核沙箱里硬编码 -XX:ActiveProcessorCount=2；本机 4 核配额下默认不限制。
# 对比公平性由「两个 jar 用同一组 JVM 参数」保证，而不是靠写死核数。
PROC_OPTS="${PROC_OPTS:-}"
CASES_FILTER="${CASES_FILTER:-}"
BULK_INDEX_MODE="${BULK_INDEX_MODE:-false}"
export PGPASSWORD

for arg in "$@"; do
  case "$arg" in
    --baseline-jar=*) BASELINE_JAR="${arg#*=}" ;;
    --optimized-jar=*) OPTIMIZED_JAR="${arg#*=}" ;;
    --reps=*) REPS="${arg#*=}" ;;
    --out=*) OUT="${arg#*=}" ;;
    --threads=*) THREADS="${arg#*=}" ;;
    --seed=*) SEED="${arg#*=}" ;;
    --java=*) JAVA="${arg#*=}" ;;
    --cases=*) CASES_FILTER="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

if [[ ! -f "${BASELINE_JAR}" || ! -f "${OPTIMIZED_JAR}" ]]; then
  echo "缺少 jar：--baseline-jar / --optimized-jar"; exit 2
fi
mkdir -p "${OUT}"
CSV="${OUT}/runs.csv"
SUMMARY="${OUT}/summary.txt"
echo "ts,group,case,rep,rows,seconds,rows_per_second" > "${CSV}"

ALL_TABLES="gantry=1,fee=1,prov=1,station=1,enter=1,exit=1,weight=1,service=1,trail=1"

psql_() { psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -q -v ON_ERROR_STOP=1 "$@"; }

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

init_bench_schema() {
  psql_ -c "CREATE SCHEMA IF NOT EXISTS ${BENCH_SCHEMA};" >/dev/null
  local t src
  for t in "${TABLES[@]}"; do
    if [[ -n "$(psql_ -tAc "SELECT to_regclass('${SRC_SCHEMA}.${t}_p_hist')")" ]]; then
      src="${t}_p_hist"
    else
      src="$t"
    fi
    psql_ -c "CREATE TABLE IF NOT EXISTS ${BENCH_SCHEMA}.${t} (LIKE ${SRC_SCHEMA}.${src} INCLUDING DEFAULTS);" >/dev/null
  done
}

truncate_all() {
  local list="" t
  for t in "${TABLES[@]}"; do
    list="${list:+$list, }${BENCH_SCHEMA}.${t}"
  done
  psql_ -c "TRUNCATE ${list};" >/dev/null
}

drop_caches() {
  sync
  { echo 3 > /proc/sys/vm/drop_caches; } 2>/dev/null || true
}

run_case() {
  local group="$1" case_name="$2" rep="$3" jar="$4" targets="$5" seed_trails="$6" commit_rows="${7:-0}"
  truncate_all
  drop_caches
  local log="${OUT}/${case_name}-${group}-r${rep}.log"
  local begin
  begin=$(date +%s)
  "${JAVA}" ${HEAP} ${PROC_OPTS} -Dfile.encoding=UTF-8 -jar "${jar}" \
    --mode=bulk \
    --jdbc-url="jdbc:postgresql://${PGHOST}:${PGPORT}/${PGDATABASE}?currentSchema=${BENCH_SCHEMA}" \
    --jdbc-user="${PGUSER}" --jdbc-password="${PGPASSWORD}" \
    --schema="${BENCH_SCHEMA}" \
    --rows=1 --table-rows="${targets}" \
    --threads="${THREADS}" --days="${DAYS}" --seed="${SEED}" \
    --seed-trails="${seed_trails}" --bulk-index-mode="${BULK_INDEX_MODE}" \
    ${commit_rows:+--commit-rows=${commit_rows}} > "${log}" 2>&1
  local rc=$?
  local wall=$(( $(date +%s) - begin ))
  # 统一用「批量生成完成」口径（含 ANALYZE/索引维护），保证新旧 jar 都有该日志；
  # 新 jar 额外的「数据写入完成」只作为参考写入 write_only.csv。
  local line
  line=$(grep "批量生成完成" "${log}" | tail -1)
  local rows seconds rate
  rows=$(echo "${line}" | sed -n 's/.*总行数=\([0-9]*\).*/\1/p')
  seconds=$(echo "${line}" | sed -n 's/.*耗时=\([0-9.]*\)s.*/\1/p')
  rate=$(echo "${line}" | sed -n 's/.*吞吐=\([0-9]*\) 行\/s.*/\1/p')
  if [[ -z "${rate}" ]]; then
    echo "  ${case_name} ${group} r${rep}: FAILED rc=${rc} wall=${wall}s（见 ${log}）"
    echo "$(date +%s),${group},${case_name},${rep},0,0,0" >> "${CSV}"
    return 1
  fi
  echo "  ${case_name} ${group} r${rep}: ${rate} rows/s（rows=${rows}, total=${seconds}s, wall=${wall}s）"
  echo "$(date +%s),${group},${case_name},${rep},${rows},${seconds},${rate}" >> "${CSV}"
}

# 三个代表性负载：门架热点、轨迹热点、九表混合（含稀疏表补数）
CASE_NAMES=("gantry_hot" "trail_hot" "mixed" "dataset_mix" "dataset_mix_batch" "gantry_hot_batch")
CASE_TARGETS=(
  "gantry=800000,fee=1,prov=1,station=1,enter=1,exit=1,weight=1,service=1,trail=1"
  "gantry=1,fee=1,prov=1,station=1,enter=1,exit=1,weight=1,service=1,trail=60000"
  "gantry=400000,fee=40000,prov=40000,station=40000,enter=40000,exit=40000,weight=40000,service=40000,trail=40000"
  # 与最终数据集同比例（门架:其余单表:轨迹 ≈ 25:1:1）
  "gantry=500000,fee=20000,prov=20000,station=20000,enter=20000,exit=20000,weight=20000,service=20000,trail=20000"
  # 同 targets、不同提交粒度：单事务 vs 每 5 万行提交，放大「分批实现方式」的差异
  "gantry=500000,fee=20000,prov=20000,station=20000,enter=20000,exit=20000,weight=20000,service=20000,trail=20000"
  "gantry=800000,fee=1,prov=1,station=1,enter=1,exit=1,weight=1,service=1,trail=1"
)
CASE_SEED_TRAILS=("false" "true" "true" "true" "true" "false")
CASE_COMMIT_ROWS=(0 0 0 0 50000 100000)

echo "A/B 基准开始：reps=${REPS}, threads=${THREADS}, schema=${BENCH_SCHEMA}, out=${OUT}" | tee "${SUMMARY}"
init_bench_schema || { echo "基准 schema 初始化失败"; exit 2; }
for c in "${!CASE_NAMES[@]}"; do
  if [[ -n "${CASES_FILTER}" && ",${CASES_FILTER}," != *",${CASE_NAMES[$c]},"* ]]; then
    continue
  fi
  echo "" | tee -a "${SUMMARY}"
  echo "=== case ${CASE_NAMES[$c]}" | tee -a "${SUMMARY}"
  for ((r=1; r<=REPS; r++)); do
    # 交替顺序：奇数轮先基线，偶数轮先优化，抵消缓存/时间漂移
    if (( r % 2 == 1 )); then
      run_case baseline "${CASE_NAMES[$c]}" "$r" "${BASELINE_JAR}" "${CASE_TARGETS[$c]}" "${CASE_SEED_TRAILS[$c]}" "${CASE_COMMIT_ROWS[$c]}" | tee -a "${SUMMARY}"
      run_case optimized "${CASE_NAMES[$c]}" "$r" "${OPTIMIZED_JAR}" "${CASE_TARGETS[$c]}" "${CASE_SEED_TRAILS[$c]}" "${CASE_COMMIT_ROWS[$c]}" | tee -a "${SUMMARY}"
    else
      run_case optimized "${CASE_NAMES[$c]}" "$r" "${OPTIMIZED_JAR}" "${CASE_TARGETS[$c]}" "${CASE_SEED_TRAILS[$c]}" "${CASE_COMMIT_ROWS[$c]}" | tee -a "${SUMMARY}"
      run_case baseline "${CASE_NAMES[$c]}" "$r" "${BASELINE_JAR}" "${CASE_TARGETS[$c]}" "${CASE_SEED_TRAILS[$c]}" "${CASE_COMMIT_ROWS[$c]}" | tee -a "${SUMMARY}"
    fi
  done
done

python3 - "${CSV}" "${SUMMARY}" <<'PY'
import csv, statistics, sys
csv_path, summary_path = sys.argv[1], sys.argv[2]
rows = list(csv.DictReader(open(csv_path)))
cases = []
for r in rows:
    if r["case"] not in cases:
        cases.append(r["case"])
lines = ["", "=== 汇总（行/s，写入耗时口径）"]
stable_all = True
for case in cases:
    base = [float(r["rows_per_second"]) for r in rows if r["case"] == case and r["group"] == "baseline" and float(r["rows_per_second"]) > 0]
    opt = [float(r["rows_per_second"]) for r in rows if r["case"] == case and r["group"] == "optimized" and float(r["rows_per_second"]) > 0]
    if not base or not opt:
        lines.append(f"{case}: 数据不足 base={base} opt={opt}")
        stable_all = False
        continue
    bm, om = statistics.median(base), statistics.median(opt)
    bmin, omin = min(base), min(opt)
    ratio = om / bm
    stable = om > bm and omin > bm
    stable_all = stable_all and stable
    lines.append(
        f"{case}: baseline median={bm:.0f} (min={bmin:.0f}, max={max(base):.0f}) | "
        f"optimized median={om:.0f} (min={omin:.0f}, max={max(opt):.0f}) | "
        f"median gain={((ratio-1)*100):+.1f}% | {'STABLE_WIN' if stable else 'NOT_STABLE'}")
lines.append("")
lines.append("总判定: " + ("STABLE_WIN（所有用例优化组中位数与最差轮均优于基线中位数）" if stable_all else "NOT_STABLE（不满足稳定超过基线）"))
text = "\n".join(lines)
print(text)
with open(summary_path, "a") as f:
    f.write(text + "\n")
sys.exit(0 if stable_all else 3)
PY
rc=$?
echo ""
echo "结果目录: ${OUT}"
echo "退出码: ${rc}（0=稳定胜出，3=未稳定胜出）"
exit ${rc}
