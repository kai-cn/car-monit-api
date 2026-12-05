#!/usr/bin/env bash
# ============================================================================
# 三类流水查询接口压测矩阵
#
# 覆盖：
#   - 门架抓拍 /base/snapshotflow/list
#   - 收费流水 /base/feerecords/list
#   - 车辆轨迹 /carTrackQueryByCarNo
#   - 时间窗 1d / 7d / 31d / 365d
#   - 车牌精确、车牌片段、维度名称模糊
#   - 并发 8 / 32 / 64
#
# 用法：
#   ./scripts/api-loadtest.sh --base-url=http://127.0.0.1:9902 --token=xxx
#   ./scripts/api-loadtest.sh --base-url=... --quick=true     # 仅 1d + 7d，2 个并发档
#
# 前置：目标 API 已启动、库中有数据、账号/内部令牌可用（--headers）。
# 输出：target/loadtest/<timestamp>/{summary.txt,*.csv,*.json,*.log}
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
JAR="${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"

BASE_URL="http://127.0.0.1:9902"
TOKEN=""
QUICK=false
DURATION=60
PLATE_POOL=500
PLATE_FILE=""
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${MODULE_DIR}/target/loadtest/${STAMP}"

for arg in "$@"; do
  case "$arg" in
    --base-url=*) BASE_URL="${arg#*=}" ;;
    --token=*) TOKEN="${arg#*=}" ;;
    --quick=*) QUICK="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --plate-pool=*) PLATE_POOL="${arg#*=}" ;;
    --plate-file=*) PLATE_FILE="${arg#*=}" ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

mkdir -p "${OUT_DIR}"
HEADERS=""
if [[ -n "${TOKEN}" ]]; then HEADERS="X-Internal-Token:${TOKEN}"; fi
# 车牌文件用数组传递：`${VAR:+--opt="$VAR"}` 里的引号是字面量，会把引号一起塞进参数
PLATE_ARG=()
if [[ -n "${PLATE_FILE}" ]]; then PLATE_ARG=(--plate-file="${PLATE_FILE}"); fi

if [[ "${QUICK}" == "true" ]]; then
  WINDOWS=("1d" "7d")
  THREADS=(8 32)
else
  WINDOWS=("1d" "7d" "31d" "365d")
  THREADS=(8 32 64)
fi

run_case() {
  local name="$1" url="$2" query="$3" threads="$4"
  local log="${OUT_DIR}/${name}-t${threads}.log"
  echo "==> ${name} threads=${threads}"
  java -Xmx512m -jar "${JAR}" loadtest \
    --url="${url}" \
    --query="${query}" \
    --headers="${HEADERS}" \
    --threads="${threads}" \
    --duration="${DURATION}" \
    --warmup=10 \
    --ramp=5 \
    --plate-pool="${PLATE_POOL}" \
    "${PLATE_ARG[@]}" \
    --label="${name}-t${threads}" \
    --summary-csv="${OUT_DIR}/summary.csv" \
    --csv="${OUT_DIR}/${name}-t${threads}.csv" \
    --json="${OUT_DIR}/${name}-t${threads}.json" 2>&1 | tee "${log}" || true
}

now_ms() { date +%s%3N; }
END_MS=$(now_ms)
START_MS=$((END_MS - 86400000))
START7_MS=$((END_MS - 7*86400000))
START31_MS=$((END_MS - 31*86400000))
START365_MS=$((END_MS - 365*86400000))

# 时间参数必须 URL 编码：HTTP 请求行里不能出现空格，裸空格会被 Tomcat 直接 400。
# 后端 Mapper 用 to_timestamp(...,'yyyy-mm-dd HH24:MI:SS') 严格解析，所以只能编码不能换成 T 分隔。
fmt() { date -d "@$(($1/1000))" '+%Y-%m-%d%%20%H:%M:%S'; }

echo "压测输出目录: ${OUT_DIR}" | tee "${OUT_DIR}/summary.txt"
{
  echo "baseUrl=${BASE_URL}"
  echo "duration=${DURATION}s per case"
  echo "windows=${WINDOWS[*]}"
  echo "threads=${THREADS[*]}"
} >> "${OUT_DIR}/summary.txt"

for w in "${WINDOWS[@]}"; do
  case "$w" in
    1d) S=${START_MS} ;;
    7d) S=${START7_MS} ;;
    31d) S=${START31_MS} ;;
    365d) S=${START365_MS} ;;
  esac
  BT="$(fmt "$S")"
  ET="$(fmt "$END_MS")"

  for t in "${THREADS[@]}"; do
    # 参数名必须与后端 Mapper/VO 对齐，否则时间窗被静默忽略、查询退化成全表扫描：
    #   门架 applyTime1/applyTime2 + platenumber
    #   收费 inApplyTime1/inApplyTime2 + vehicleplate（Mapper 用的是 inApplyTime*）
    #   轨迹 carNo + applyTime1/applyTime2（CarParaVO）
    # 门架：时间窗 + 车牌片段（最常见的模糊检索）
    run_case "snapshot-${w}-plate" "${BASE_URL}/base/snapshotflow/list" \
      "pageNum=1&pageSize=20&applyTime1=${BT}&applyTime2=${ET}&platenumber=\${plate}" "${t}"
    # 收费：时间窗 + 车牌片段
    run_case "fee-${w}-plate" "${BASE_URL}/base/feerecords/list" \
      "pageNum=1&pageSize=20&inApplyTime1=${BT}&inApplyTime2=${ET}&vehicleplate=\${plate}" "${t}"
    # 轨迹：时间窗 + 车牌
    run_case "track-${w}-plate" "${BASE_URL}/base/sysutil/carTrackQueryByCarNo" \
      "pageNum=1&pageSize=20&applyTime1=${BT}&applyTime2=${ET}&carNo=\${plate}" "${t}"
    # 维度名称模糊（仅 7d 档，避免矩阵爆炸）
    if [[ "$w" == "7d" ]]; then
      run_case "snapshot-${w}-org" "${BASE_URL}/base/snapshotflow/list" \
        "pageNum=1&pageSize=20&applyTime1=${BT}&applyTime2=${ET}&orgname=%E5%90%89%E5%AE%89" "${t}"
      run_case "fee-${w}-section" "${BASE_URL}/base/feerecords/list" \
        "pageNum=1&pageSize=20&inApplyTime1=${BT}&inApplyTime2=${ET}&sectionname=%E4%B8%9C" "${t}"
    fi
  done
done

echo "全部用例完成，结果在 ${OUT_DIR}" | tee -a "${OUT_DIR}/summary.txt"
if [[ -f "${OUT_DIR}/summary.csv" ]]; then
  echo "---- summary.csv ----" | tee -a "${OUT_DIR}/summary.txt"
  cat "${OUT_DIR}/summary.csv" | tee -a "${OUT_DIR}/summary.txt"
else
  echo "警告：没有产生 summary.csv，检查上面的用例日志" | tee -a "${OUT_DIR}/summary.txt"
  exit 3
fi
