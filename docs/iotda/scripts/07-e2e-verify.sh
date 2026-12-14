#!/usr/bin/env bash
# @description IoTDA 数据链路端到端联调脚本。
#              预检 → 记录 Kafka 基线 → 起桥接 → 灌数 → 统计增量 → 收尾，逐跳输出结果。
#              设计原则：任何一步失败都立即停下并说清原因，不做「继续跑完再报错」。
# @author workbuddy
# @date 2026-12-14
#
# 用法（在 WSL 内执行）：
#   bash docs/iotda/scripts/07-e2e-verify.sh
#   bash docs/iotda/scripts/07-e2e-verify.sh --precheck-only
#   bash docs/iotda/scripts/07-e2e-verify.sh --sink=stdout --trips=3
#
# 环境变量：见 docs/iotda/04-数据链路联调手册.md §2

set -uo pipefail

# ---------- 常量 ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
FLINK_DIR="${REPO_ROOT}/car-monit-flink"
JAR_BRIDGE="${FLINK_DIR}/flink-trail-iotda-bridge/target/flink-trail-iotda-bridge-1.0.0.jar"
JAR_SIM="${FLINK_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"

KAFKA_CONTAINER="${KAFKA_CONTAINER:-kafka4.0}"
KAFKA_BOOTSTRAP_HOST="${KAFKA_BOOTSTRAP_HOST:-127.0.0.1:9092}"
TOPIC="${KAFKA_TOPIC:-traffic.raw.v1}"
DLQ_TOPIC="${KAFKA_DLQ_TOPIC:-traffic-invalid-dlq}"

SINK="${IOTDA_SINK:-kafka}"
TRIPS="${E2E_TRIPS:-5}"
INTERVAL_MS="${E2E_INTERVAL_MS:-200}"
SETTLE_SECONDS="${E2E_SETTLE_SECONDS:-15}"
PRECHECK_ONLY=0

BRIDGE_LOG=""
BRIDGE_PID=""

# ---------- 参数 ----------
for arg in "$@"; do
    case "$arg" in
        --precheck-only) PRECHECK_ONLY=1 ;;
        --sink=*)        SINK="${arg#*=}" ;;
        --trips=*)       TRIPS="${arg#*=}" ;;
        --interval-ms=*) INTERVAL_MS="${arg#*=}" ;;
        --settle=*)      SETTLE_SECONDS="${arg#*=}" ;;
        -h|--help)
            sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "未知参数: $arg（-h 查看用法）" >&2; exit 2 ;;
    esac
done

# ---------- 输出 ----------
RED=''; GREEN=''; YELLOW=''; DIM=''; RESET=''
if [ -t 1 ]; then
    RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; DIM=$'\033[2m'; RESET=$'\033[0m'
fi
PASS=0; FAIL=0; SKIP=0

ok()    { printf '%s  PASS %s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS + 1)); }
bad()   { printf '%s  FAIL %s %s\n' "$RED"   "$RESET" "$1"; FAIL=$((FAIL + 1)); }
skip()  { printf '%s  SKIP %s %s\n' "$YELLOW" "$RESET" "$1"; SKIP=$((SKIP + 1)); }
info()  { printf '%s       %s%s\n' "$DIM" "$1" "$RESET"; }
head2() { printf '\n%s== %s ==%s\n' "$DIM" "$1" "$RESET"; }

die() {
    printf '\n%s中止：%s%s\n' "$RED" "$1" "$RESET" >&2
    [ -n "${2:-}" ] && printf '%s\n' "$2" >&2
    exit 1
}

cleanup() {
    if [ -n "$BRIDGE_PID" ] && kill -0 "$BRIDGE_PID" 2>/dev/null; then
        kill "$BRIDGE_PID" 2>/dev/null || true
        wait "$BRIDGE_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

# ---------- Java 探测 ----------
# 本机 WSL 里只有 JDK 8，而项目要求 17。优先用 WSL 原生 17，其次借用 Windows 的 JDK。
detect_java() {
    local cand
    for cand in "${JAVA_HOME:-}/bin/java" "$(command -v java 2>/dev/null || true)"; do
        [ -x "$cand" ] || continue
        if "$cand" -version 2>&1 | head -1 | grep -qE '"(1\.)?(1[7-9]|[2-9][0-9])'; then
            echo "$cand"; return 0
        fi
    done
    # 退路：调用 Windows 的 JDK（WSL interop）。参数里的路径需要用 Windows 形式。
    for cand in /mnt/d/jdk/temurin-17/jdk-17.0.21+9/bin/java.exe \
                /mnt/c/Program\ Files/Eclipse\ Adoptium/jdk-17*/bin/java.exe; do
        [ -x "$cand" ] || continue
        echo "$cand"; return 0
    done
    return 1
}

# 把 Linux 路径转成 java 可用的路径（Windows JDK 需要 Windows 路径）
jar_path() {
    case "$JAVA_BIN" in
        *.exe) wslpath -w "$1" ;;
        *)     printf '%s' "$1" ;;
    esac
}

# ---------- Kafka 辅助 ----------
kafka_exec() {
    docker exec "$KAFKA_CONTAINER" "$@" 2>/dev/null
}

topic_latest_offset() {
    kafka_exec /opt/kafka/bin/kafka-run-class.sh kafka.tools.GetOffsetShell \
        --bootstrap-server "$KAFKA_BOOTSTRAP_HOST" --topic "$1" --time -1 \
        | awk -F: '{s += $NF} END {print s + 0}'
}

# ======================================================================
# 1. 预检
# ======================================================================
head2 "1. 预检"

if JAVA_BIN="$(detect_java)"; then
    ok "Java 17+：${JAVA_BIN}"
else
    die "找不到 Java 17+" "本机 WSL 通常只有 JDK 8。请设置 JAVA_HOME 指向 JDK 17，或确认 /mnt/d/jdk/temurin-17 存在。"
fi

[ -f "$JAR_BRIDGE" ] && ok "桥接 jar 存在" || die "缺少桥接 jar" "先执行：mvn -pl flink-trail-iotda-bridge -am -DskipTests package"
[ -f "$JAR_SIM" ]    && ok "模拟器 jar 存在" || die "缺少模拟器 jar" "先执行：mvn -pl flink-trail-simulator -am -DskipTests package"

if docker ps --format '{{.Names}}' | grep -qx "$KAFKA_CONTAINER"; then
    ok "Kafka 容器 ${KAFKA_CONTAINER} 运行中"
else
    die "Kafka 容器 ${KAFKA_CONTAINER} 未运行" "执行：docker start ${KAFKA_CONTAINER}"
fi

for t in "$TOPIC" "$DLQ_TOPIC"; do
    if kafka_exec /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA_BOOTSTRAP_HOST" \
            --describe --topic "$t" >/dev/null; then
        ok "topic 存在：${t}"
    else
        die "topic 不存在：${t}" "执行：docker exec ${KAFKA_CONTAINER} /opt/kafka/bin/kafka-topics.sh --bootstrap-server ${KAFKA_BOOTSTRAP_HOST} --create --if-not-exists --topic ${t} --partitions 1 --replication-factor 1"
    fi
done

MISSING=""
for v in IOTDA_ACCESS_KEY IOTDA_ACCESS_CODE; do
    [ -n "${!v:-}" ] || MISSING="${MISSING} ${v}"
done
if [ -z "${IOTDA_AMQP_HOST:-}" ] && [ -z "${IOTDA_AMQP_URL:-}" ] && [ -z "${IOTDA_UUCID:-}" ]; then
    MISSING="${MISSING} IOTDA_AMQP_HOST(或 IOTDA_AMQP_URL / IOTDA_UUCID)"
fi
if [ -n "$MISSING" ]; then
    skip "AMQP 凭证未提供（缺:${MISSING}）"
    info "接入凭证：控制台「实例详情 → 预置接入凭证」"
    info "接入地址：控制台「实例详情 → 应用接入 → AMQPS (5671)」整行复制给 IOTDA_AMQP_HOST"
else
    ok "AMQP 凭证已提供"
fi

MISSING_SIM=""
for v in IOTDA_DEVICE_ID IOTDA_DEVICE_SECRET; do
    [ -n "${!v:-}" ] || MISSING_SIM="${MISSING_SIM} ${v}"
done
if [ -n "$MISSING_SIM" ]; then
    skip "设备凭据未提供（缺:${MISSING_SIM}）"
else
    ok "设备凭据已提供"
fi

if [ "$PRECHECK_ONLY" -eq 1 ]; then
    printf '\n预检结束：PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
    exit 0
fi

[ -z "$MISSING" ]     || die "无法继续：缺少 AMQP 凭证" "补齐环境变量后重跑，见 docs/iotda/04-数据链路联调手册.md §2.1"
[ -z "$MISSING_SIM" ] || die "无法继续：缺少设备凭据" "补齐环境变量后重跑，见 docs/iotda/04-数据链路联调手册.md §2.2"

# ======================================================================
# 2. Kafka 基线
# ======================================================================
head2 "2. Kafka 基线"

BASE_OFFSET="$(topic_latest_offset "$TOPIC")"
BASE_DLQ="$(topic_latest_offset "$DLQ_TOPIC")"
ok "基线：${TOPIC}=${BASE_OFFSET} 条，${DLQ_TOPIC}=${BASE_DLQ} 条"

# ======================================================================
# 3. 起桥接
# ======================================================================
head2 "3. 启动桥接（sink=${SINK}）"

BRIDGE_LOG="$(mktemp -t iotda-bridge-XXXXXX.log)"
BRIDGE_JAR="$(jar_path "$JAR_BRIDGE")"
IOTDA_SINK="$SINK" "$JAVA_BIN" -jar "$BRIDGE_JAR" >"$BRIDGE_LOG" 2>&1 &
BRIDGE_PID=$!

# 最多等 20 秒，看到「桥接启动」或进程退出就往下走
for _ in $(seq 1 20); do
    if grep -q "IoTDA 桥接启动" "$BRIDGE_LOG" 2>/dev/null; then
        ok "桥接已启动（pid=${BRIDGE_PID}）"
        break
    fi
    if ! kill -0 "$BRIDGE_PID" 2>/dev/null; then
        bad "桥接启动即退出"
        info "日志末尾："
        tail -15 "$BRIDGE_LOG" | sed 's/^/         /' >&2
        die "桥接未能启动" "常见原因：accessCode 失效（重新预置过）、接入地址填错、出网被拦"
    fi
    sleep 1
done

if ! grep -q "IoTDA 桥接启动" "$BRIDGE_LOG" 2>/dev/null; then
    bad "桥接 20 秒内未打印启动日志"
    tail -15 "$BRIDGE_LOG" | sed 's/^/         /' >&2
    die "桥接未就绪" ""
fi

# ======================================================================
# 4. 灌数
# ======================================================================
head2 "4. 模拟器上报（trips=${TRIPS}, interval=${INTERVAL_MS}ms）"

SIM_JAR="$(jar_path "$JAR_SIM")"
SIM_LOG="$(mktemp -t iotda-sim-XXXXXX.log)"
"$JAVA_BIN" -jar "$SIM_JAR" --mode=iotda --trips="$TRIPS" --interval-ms="$INTERVAL_MS" \
    >"$SIM_LOG" 2>&1
SIM_RC=$?

SIM_SUMMARY="$(grep -o 'IoTDA 上报结束:.*' "$SIM_LOG" | tail -1)"
if [ "$SIM_RC" -eq 0 ] && [ -n "$SIM_SUMMARY" ]; then
    ok "模拟器完成：${SIM_SUMMARY#IoTDA 上报结束: }"
else
    bad "模拟器异常退出（rc=${SIM_RC}）"
    tail -15 "$SIM_LOG" | sed 's/^/         /' >&2
fi

# ======================================================================
# 5. 等待桥接消费完
# ======================================================================
head2 "5. 等待桥接消费（最多 ${SETTLE_SECONDS}s）"

for i in $(seq 1 "$SETTLE_SECONDS"); do
    sleep 1
    if grep -q "运行指标" "$BRIDGE_LOG" 2>/dev/null; then
        break
    fi
done
sleep 2

# ======================================================================
# 6. 统计增量
# ======================================================================
head2 "6. 结果统计"

NEW_OFFSET="$(topic_latest_offset "$TOPIC")"
NEW_DLQ="$(topic_latest_offset "$DLQ_TOPIC")"
DELTA=$((NEW_OFFSET - BASE_OFFSET))
DLQ_DELTA=$((NEW_DLQ - BASE_DLQ))

if [ "$DELTA" -gt 0 ]; then
    ok "新增 ${DELTA} 条进入 ${TOPIC}"
else
    bad "新增 0 条——第 ②③ 段未打通"
fi

if [ "$DLQ_DELTA" -gt 0 ]; then
    bad "新增 ${DLQ_DELTA} 条进入 DLQ（字段映射失败，看 reasonCode）"
else
    ok "DLQ 无新增"
fi

BRIDGE_METRICS="$(grep -o '运行指标:.*' "$BRIDGE_LOG" | tail -1)"
if [ -n "$BRIDGE_METRICS" ]; then
    info "桥接指标：${BRIDGE_METRICS#运行指标: }"
fi

# ======================================================================
# 7. 抽样
# ======================================================================
if [ "$DELTA" -gt 0 ]; then
    head2 "7. 抽样一条"
    kafka_exec /opt/kafka/bin/kafka-console-consumer.sh \
        --bootstrap-server "$KAFKA_BOOTSTRAP_HOST" --topic "$TOPIC" \
        --from-beginning --max-messages 1 \
        | head -c 1200
    echo
fi

# ======================================================================
# 8. 收尾
# ======================================================================
head2 "8. 收尾"
info "桥接日志：${BRIDGE_LOG}"
info "模拟器日志：${SIM_LOG}"
info "（日志未删除，排查用；确认无用后可自行清理 /tmp）"

printf '\n汇总：PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
