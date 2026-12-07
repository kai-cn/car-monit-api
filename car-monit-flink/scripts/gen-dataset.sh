#!/usr/bin/env bash
# ============================================================================
# 容量受限环境的数据集生成器（门架/流水/轨迹按同一行程自洽生成）。
#
# 设计目标：先算磁盘预算，再决定规模；宁可少造，也不能跑到 95% 时因磁盘满
# 回滚全部数据（COPY 长事务在磁盘满时会整批失败）。
#
# 用法：
#   # 1) 只看磁盘投影，不写库
#   ./scripts/gen-dataset.sh --plan
#   # 2) 生成（会先 TRUNCATE，必须显式 --truncate）
#   ./scripts/gen-dataset.sh --truncate --gantry=18000000 --side=700000 --trail=700000
#
# 关键参数（其余用环境变量）：
#   --gantry=N      门架流水目标行数，默认 18,000,000
#   --side=N        其余 7 张流水表各自行数，默认 700,000
#   --trail=N       轨迹表目标行数，默认 700,000
#   --threads=N     生成并行度，默认 2（cgroup 2 核环境的最优实测值）
#   --days=N        时间跨度，默认 90
#   --commit-rows=N 每 N 行提交一次 COPY，默认 200000（约束 WAL 峰值）
#   --no-bulk-index 不删二级索引（默认删，导入后按 03-indexes.sql 重建）
#   --no-resume     不启用断点续跑（默认启用）
#   --truncate      生成前 TRUNCATE 全部 9 张表（破坏性，必须显式给）
#   --plan          只打印容量投影与判定，不执行
#
# 行宽实测（PostgreSQL 16，含索引，2026-12-07 本沙箱）：
#   门架 664 B、轨迹 3.2 KB、收费 575 B、省界抓拍 590 B、卡站 480 B、
#   入口 305 B、出口 435 B、称重 950 B、服务区 510 B。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-${ROOT}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"

PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-gaussdb}"
PGPASSWORD="${PGPASSWORD:-gaussdb}"
PGDATABASE="${PGDATABASE:-ruoyi}"
PGSCHEMA="${PGSCHEMA:-jl_data01}"
export PGPASSWORD

GANTRY=18000000
SIDE=700000
TRAIL=700000
THREADS=2
DAYS=90
COMMIT_ROWS=200000
BULK_INDEX_MODE=true
RESUME=true
DO_TRUNCATE=false
PLAN_ONLY=false
DISK_PATH="${DISK_PATH:-/var/lib/postgresql}"
FORCE=false

for arg in "$@"; do
  case "$arg" in
    --gantry=*) GANTRY="${arg#*=}" ;;
    --side=*) SIDE="${arg#*=}" ;;
    --trail=*) TRAIL="${arg#*=}" ;;
    --threads=*) THREADS="${arg#*=}" ;;
    --days=*) DAYS="${arg#*=}" ;;
    --commit-rows=*) COMMIT_ROWS="${arg#*=}" ;;
    --no-bulk-index) BULK_INDEX_MODE=false ;;
    --no-resume) RESUME=false ;;
    --truncate) DO_TRUNCATE=true ;;
    --plan) PLAN_ONLY=true ;;
    --force) FORCE=true ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

# 含索引的行宽（字节）。数字来自本机实测，偏保守；换库/改索引后应重测。
BYTES_GANTRY=664
BYTES_TRAIL=3277
BYTES_FEE=575
BYTES_PROV=590
BYTES_STATION=480
BYTES_ENTER=305
BYTES_EXIT=435
BYTES_WEIGHT=950
BYTES_SERVICE=510

project=$(( GANTRY * BYTES_GANTRY + TRAIL * BYTES_TRAIL
            + SIDE * (BYTES_FEE + BYTES_PROV + BYTES_STATION + BYTES_ENTER
                      + BYTES_EXIT + BYTES_WEIGHT + BYTES_SERVICE) ))
# WAL/索引重建排序/临时文件预留 20%，并至少留 2 GiB 给系统与工具。
# 本机实测：WAL 目录在低 max_wal_size 下会复用现有段，索引排序临时空间约为键集大小（<1 GiB/千万行）。
reserve=$(( project * 20 / 100 + 2 * 1024 * 1024 * 1024 ))
need=$(( project + reserve ))
avail_kb=$(df -Pk "${DISK_PATH}" | tail -1 | awk '{print $4}')
avail=$(( avail_kb * 1024 ))

human() { awk -v b="$1" 'BEGIN{printf "%.2f GiB", b/1024/1024/1024}'; }
echo "[plan] 目标: 门架=${GANTRY} 其余7表各=${SIDE} 轨迹=${TRAIL}"
echo "[plan] 数据投影=$(human ${project})，含 WAL/临时预留=$(human ${need})，磁盘可用=$(human ${avail})"
if (( need > avail )); then
  echo "[plan] 判定: 磁盘不足。请降低 --gantry/--side/--trail，或设置 DISK_PATH 指向更大的卷。"
  if [[ "${PLAN_ONLY}" == "true" || "${FORCE}" != "true" ]]; then
    exit 3
  fi
else
  echo "[plan] 判定: 容量满足（预留 $(human $((avail - need)))）。"
fi

if [[ "${PLAN_ONLY}" == "true" ]]; then
  exit 0
fi
if [[ ! -f "${JAR}" ]]; then
  echo "缺少模拟器 jar: ${JAR}（先执行 mvn -DskipTests package）" >&2
  exit 2
fi

PSQL=(psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -v ON_ERROR_STOP=1 -q)
TABLES=(zdata_trail_fitting
        ods_szdn_province_border_vehicle_weight_newstructure
        ods_rt_szdn_snapshot_flow_addcode
        ods_rt_szdn_snapshot_flow_provcapture_addcode
        ods_rt_szdn_snapshot_flow_stationcapture_addcode
        ods_lwzxsfsj_fee_records_01
        ods_lwzxsfsj_fee_station_enter_01
        ods_lwzxsfsj_fee_station_exit_01
        ods_cxzt_fwqclls)

if [[ "${DO_TRUNCATE}" == "true" ]]; then
  echo "[gen] TRUNCATE 9 张表 ..."
  list=$(IFS=,; echo "${TABLES[*]}")
  "${PSQL[@]}" -c "TRUNCATE ${PGSCHEMA}.${list//,/,${PGSCHEMA}.}" || exit 3
else
  echo "[gen] 未指定 --truncate，将在现有数据上追加（行数目标为绝对目标，不是增量）。"
  echo "      如果现有行数已超过目标，生成器会立即退出。"
fi

TARGETS="gantry=${GANTRY},fee=${SIDE},prov=${SIDE},station=${SIDE},enter=${SIDE},exit=${SIDE},weight=${SIDE},service=${SIDE},trail=${TRAIL}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="${ROOT}/target/gen-dataset-${STAMP}.log"
mkdir -p "$(dirname "${LOG}")"
echo "[gen] 日志: ${LOG}"

"${JAVA}" -Xms256m -Xmx700m -XX:ActiveProcessorCount=2 -Dfile.encoding=UTF-8 -jar "${JAR}" \
  --mode=bulk \
  --jdbc-url="jdbc:postgresql://${PGHOST}:${PGPORT}/${PGDATABASE}?currentSchema=${PGSCHEMA}" \
  --jdbc-user="${PGUSER}" --jdbc-password="${PGPASSWORD}" \
  --rows=1 --table-rows="${TARGETS}" \
  --threads="${THREADS}" --days="${DAYS}" \
  --seed="${SEED:-20261202}" --vehicle-pool="${VEHICLE_POOL:-200000}" \
  --seed-trails=true \
  --bulk-index-mode="${BULK_INDEX_MODE}" \
  --resume="${RESUME}" \
  --commit-rows="${COMMIT_ROWS}" 2>&1 | tee "${LOG}"
rc=${PIPESTATUS[0]}
if [[ ${rc} -ne 0 ]]; then
  echo "[gen] 失败 rc=${rc}，可用 --resume=true 断点续跑；日志 ${LOG}" >&2
  exit ${rc}
fi

echo "[gen] 完成。精确行数校验："
"${PSQL[@]}" -c "SELECT 'gantry' t, count(*) FROM ${PGSCHEMA}.ods_rt_szdn_snapshot_flow_addcode
  UNION ALL SELECT 'trail', count(*) FROM ${PGSCHEMA}.zdata_trail_fitting;"

echo "[gen] 后续建议："
echo "  EXPECT_GANTRY=${GANTRY} EXPECT_SIDE=${SIDE} ./scripts/verify-dataset.sh"
