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
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 3 --indexes  # 生产索引口径
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 2 --skip-queries  # 只测写入
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 1 --indexes --only columnar
#   ./pg18-columnar-100m.sh --rows 100000000 --queries-only --indexes  # 表已就位，只补查询
#     （--queries-only 必须连 --indexes 一起给，否则输出会落到无索引那轮的
#       queries-<rows>.csv 上，把原始证据覆盖掉）
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 1 --brin   # 用 BRIN 替掉日期 btree
#   ./pg18-columnar-100m.sh --rows 100000000 --reps 1 --indexes --pk-only \
#       --only heap --span-days 30 --id-mode snowflake --out <dir>  # 仅主键索引 + 分布式 ID
#
# --id-mode 做什么
# ---------------
# event_id 的形态与列类型（两种存储/所有查询共用同一表达式）：
#   seq-text      text    'HG'||lpad(g,22,'0')         历史默认，单调顺序串
#   uuid-text     text    md5(g)::uuid::text            当前生产 UUID 形态（随机）
#   uuidv7-text   text    确定性 UUIDv7 字符串           时间有序，零 DDL 改动
#   uuidv7        uuid    确定性 UUIDv7（原生 16 字节）  时间有序 + 缩键宽
#   snowflake     bigint  确定性 64 位雪花 ID           时间有序 + 8 字节（推荐目标）
# `--uuid-event-id` 保留为 `--id-mode uuid-text` 的别名，旧证据可复现。
# 每种模式的数据文件与输出文件都带模式后缀，不会互相覆盖或复用错数据。
#
# --pk-only 做什么
# ----------------
# 只建主键（`ALTER TABLE ... ADD PRIMARY KEY (event_id)`），跳过另外 3 棵非主键索引。
# 8 GiB cgroup 里 4 索引（13.8–14.6 GB）装不进 shared_buffers，只有单主键索引
# （约 2.5 GB）能在 4 GB 缓冲下跑完 1 亿行。Q1/Q2 无支撑索引，跳过并如实标注。
#
# --brin 做什么
# -------------
# 把 `(business_date, facility_id)` 那个 btree 换成 `USING brin (business_date)`。
# 两种用法：
#   --brin            只有 BRIN（隔离实验：BRIN 自己的构建成本/体积/查询收益）
#   --indexes --brin  生产形态（3 个 btree + 1 个 BRIN），量"换掉一个 btree 省多少写入"
# 输出带 `-brin` 后缀，与 `-idx`、无索引那两轮互不覆盖。
#
# 为什么值得测：append-only 表按时间顺序写入，business_date 与物理顺序强相关，
# 正是 BRIN 的适用场景。索引体积约 btree 的 1/1000，写入几乎零代价——
# 如果查询不退化，它就能把 §8.3 里"4 个索引打到 1 万行/s"的结论改写一半。
#
# --indexes 做什么
# ----------------
# 给两种存储建**逐字相同**的 4 个索引，回答"生产形态下"的三个问题：
# 索引让写入掉多少？点查是否降到毫秒？聚合是否走 index-only？
#
# 流程（v2）：建表 → 预热灌数 → CREATE INDEX（测构建耗时/体积）
#            → 每轮 TRUNCATE（保留索引）→ COPY（测带索引写入）
#
# 为什么不再沿用 v1 的"每轮 COPY 完再建索引"：那样测的是**离线回灌**
# （批量导入 + 事后排序建索引），不是生产形态。生产是索引先存在、数据持续流入，
# 每插一行维护 4 棵 B-tree——这正是要量化的代价。
#
# 100 万行档位曾测出"先 COPY 再建索引 11.26s，空表先建索引再 COPY 15.83s"，
# 那条结论说的是**一次性导入的总耗时**（建索引 + 灌数），不适用于这里：
# 本轮每次只建一次索引，之后多轮 TRUNCATE+COPY 都是"索引已存在"的形态。
#
# 注意 `--indexes` 下 `pg_total_relation_size` 含索引体积，CSV 的
# `table_bytes` 与无索引那轮**不是同一个口径**，比值要另算。
#
# 输出隔离：带索引跑出来的文件是 bench-<rows>-idx.csv / queries-<rows>-idx.csv /
# bench-<rows>-idx.log，**不覆盖**无索引的原始证据。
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
INDEXES=0
UUID_EVENT_ID=0
ID_MODE=""
PK_ONLY=0
BRIN=0
RAMP=0
SPAN_DAYS=0
SKIP_QUERIES=0
ONLY=both
QUERIES_ONLY=0
# 默认输出目录按**当前工作目录所属的 git 仓库**解析，不按脚本自身位置。
# 曾经用 dirname($0)/../..：交接文档建议"把脚本复制到 /tmp 再跑，避免边跑边改"，
# 一旦复制，$0 变成 /tmp/bench-frozen.sh，/tmp/../.. 就是 /，证据被静默写到
# //docs/flink/evidence/... 下——脚本一路"成功"，仓库里却没有新文件。
# 找不到仓库就要求显式 --out，不要猜。
REPO_ROOT="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$REPO_ROOT" ]]; then
  echo "FATAL: 当前目录不在 git 仓库内，无法确定默认输出目录；请用 --out 指定" >&2
  exit 1
fi
DEFAULT_OUT="$REPO_ROOT/docs/flink/evidence/20261213-pg18-columnar-100m"
OUT_DIR="${OUT_DIR:-$DEFAULT_OUT}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rows) ROWS="$2"; shift 2 ;;
    --reps) REPS="$2"; shift 2 ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --db) DB="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    --indexes) INDEXES=1; shift ;;
    --brin) BRIN=1; shift ;;
    --index-ramp) RAMP=1; shift ;;
    --span-days) SPAN_DAYS="$2"; shift 2 ;;
    --skip-queries) SKIP_QUERIES=1; shift ;;
    --only) ONLY="$2"; shift 2 ;;
    --queries-only) QUERIES_ONLY=1; shift ;;
    --uuid-event-id) UUID_EVENT_ID=1; shift ;;
    --id-mode) ID_MODE="$2"; shift 2 ;;
    --pk-only) PK_ONLY=1; shift ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done
# NOTE: PSQL 必须在参数解析之后组装，否则 --container / --db 被静默忽略（误连 pg18bench/bench）。
PSQL=(docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -X -q)

# event_id 形态：`--uuid-event-id` 是 `--id-mode uuid-text` 的别名。
# 默认 seq-text 保留旧证据的路径与数据文件命名（27 号及之前的命令可原样复现）。
if [[ "$UUID_EVENT_ID" == "1" ]]; then
  if [[ -n "$ID_MODE" && "$ID_MODE" != "uuid-text" ]]; then
    echo "FATAL: --uuid-event-id 与 --id-mode $ID_MODE 冲突" >&2
    exit 2
  fi
  ID_MODE="uuid-text"
fi
ID_MODE="${ID_MODE:-seq-text}"
case "$ID_MODE" in
  seq-text)    ID_TYPE="text";   ID_SUFFIX="";             ID_FILE_TAG="" ;;
  uuid-text)   ID_TYPE="text";   ID_SUFFIX="-uuid";        ID_FILE_TAG="_uuid" ;;
  uuidv7-text) ID_TYPE="text";   ID_SUFFIX="-uuidv7-text"; ID_FILE_TAG="_uuidv7text" ;;
  uuidv7)      ID_TYPE="uuid";   ID_SUFFIX="-uuidv7";      ID_FILE_TAG="_uuidv7" ;;
  snowflake)   ID_TYPE="bigint"; ID_SUFFIX="-snowflake";   ID_FILE_TAG="_snowflake" ;;
  *) echo "FATAL: 未知 --id-mode：$ID_MODE（可选 seq-text|uuid-text|uuidv7-text|uuidv7|snowflake）" >&2; exit 2 ;;
esac
# --pk-only 只有在建索引形态下才有意义：显式打开 --indexes，避免"以为在测主键其实没索引"
if [[ "$PK_ONLY" == "1" ]]; then
  INDEXES=1
fi

# 带索引的跑批全部加 -idx 后缀：绝不能覆盖无索引的原始证据
# 数据时间跨度：显式 --span-days 优先，否则沿用历史口径（ROWS/1000 秒，上限 30 天）。
# **为什么要有这个开关**：造数公式原本"想"覆盖 30 天，实际跨度由行数决定——
# 1 亿行只有 1.16 天，于是"单日聚合"命中 86% 的行，选择性完全失真（§8.7 的教训）。
# 想验证"30 天留存下按天过滤"，必须能造出真正 30 天的数据。
if (( SPAN_DAYS > 0 )); then
  SPAN_SEC=$(( SPAN_DAYS * 86400 ))
  SPAN_TAG="_span${SPAN_DAYS}d"
else
  SPAN_SEC=$(( ROWS / 1000 ))
  (( SPAN_SEC > 2592000 )) && SPAN_SEC=2592000
  SPAN_TAG=""
fi

SUFFIX=""
[[ "$INDEXES" == "1" ]] && SUFFIX="-idx"
[[ "$PK_ONLY" == "1" ]] && SUFFIX="$SUFFIX-pk"
# BRIN 那轮单独一份证据：`-brin`（只有 BRIN）或 `-idx-brin`（3 btree + BRIN）
[[ "$BRIN" == "1" ]] && SUFFIX="$SUFFIX-brin"
[[ "$RAMP" == "1" ]] && SUFFIX="$SUFFIX-ramp"
# event_id 形态：不同模式是两组数据，证据与数据文件都必须分开
SUFFIX="$SUFFIX${ID_SUFFIX}"
[[ -n "$SPAN_TAG" ]] && SUFFIX="$SUFFIX${SPAN_TAG}"

# 造数文件名必须带行数，且**必须在 --rows 解析之后**再拼。
# 曾经把它写在参数解析之前，${ROWS} 还是默认值 100000000，于是
# `--rows 1000000` 也会去读 1 亿行的文件——COPY 悄悄灌了 1 亿行，
# 看起来只是"变慢了"，很难往文件路径上想。
# UUID 形态的数据文件必须与顺序 ID 的分开：两者只差 event_id 一列，
# 但复用同一个文件会让"UUID 轮"实际跑的是顺序数据，且**不会报错**。
DATA_FILE=/tmp/bench_pg18_${ROWS}${SPAN_TAG}${ID_FILE_TAG}.bin

mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/bench-$ROWS$SUFFIX.csv"
LOG="$OUT_DIR/bench-$ROWS$SUFFIX.log"
QCSV="$OUT_DIR/queries-$ROWS$SUFFIX.csv"
PWCSV="$OUT_DIR/prewarm-$ROWS$SUFFIX.csv"
# 日志**不截断**，只追加分隔行。
#
# CSV 本来就是跨轮追加的（heap 与 columnar 两行落在同一个文件里），
# 日志却曾经每轮 `: >"$LOG"` 清空——于是出现"CSV 有两行、日志只剩最后一轮"的
# 证据缺口：heap 那轮的 PG 版本、NOTICE、失败重试全丢了。
# 跑第二批（--only columnar）时把第一批的日志覆盖掉了，事后只能从 git 里捞回来。
if [[ -s "$LOG" ]]; then
  printf '\n===== 新的一轮 %s =====\n' "$(date -Is)" >>"$LOG"
fi

say() { echo "$@" | tee -a "$LOG"; }

# 表头列数变了就不能往旧文件里追加：旧的无索引 CSV 是 7 列，后来是 9 列
# （多了 index_seconds / index_bytes），本轮再加 wal_bytes 变成 10 列。
# 直接 append 会得到错列的行，而且**不会报错**——后面读 CSV 的人会看到一堆错位的数字。
# 这里检测到表头不匹配就把旧文件改名留档，再开新文件。
HEADER="rows,storage,rep,seconds,rows_per_sec,table_bytes,bytes_per_row,index_seconds,index_bytes,wal_bytes"
if [[ -f "$CSV" ]]; then
  existing=$(head -1 "$CSV")
  if [[ "$existing" != "$HEADER" ]]; then
    mv "$CSV" "$CSV.legacy-$(date +%Y%m%d%H%M%S)"
    say "-- 旧 CSV 表头与当前列数不一致，已改名留档：$(basename "$CSV").legacy-*"
  fi
fi
if [[ ! -f "$CSV" ]]; then
  echo "$HEADER" >"$CSV"
fi

# `docker exec` 失败时会把 "OCI runtime exec failed: ..." 打到 stdout，
# 一旦这个字符串被算术展开或喂给 bc，报的错是 `OCI: unbound variable` /
# `illegal character: :`——看起来像脚本语法错，实际是容器没了。
# 所有"取一个数"的地方都必须先过这一关。
require_num() {
  local what="$1" value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    # 必须写 stderr 并**杀掉主脚本**，不能只 `exit 1`：
    # 所有调用点都是 `var=$(require_num ...)`，函数跑在命令替换的子 shell 里，
    # 那里的 exit 只结束子 shell，父脚本会拿着**空变量**继续跑。
    # 曾经因此把错误信息本身当成数字：`$((size / 1024))` 把 "FATAL: ..." 当表达式求值，
    # 报出 `line 325: FATAL: unbound variable`——一个和真正原因（造数失败）毫无关系的错误。
    echo "FATAL: $what 不是数字（容器可能已退出）：${value:0:200}" >&2
    # $$ 在子 shell 里仍是主脚本 PID，这是唯一能从命令替换里终止父进程的办法
    kill -TERM $$ 2>/dev/null || true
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
  event_id        $ID_TYPE    NOT NULL,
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

# 生产索引集：两种存储用**逐字相同**的 DDL。
# citus columnar 14.2 实测支持普通 btree 与 UNIQUE（100 万行冒烟已确认
# pg_index.indisunique），所以不需要为列存降级成"两种都普通 btree"。
# 四个索引各自对应一类真实查询，不是"多建几个跑分好看"：
#   UNIQUE(event_id)                 详情页按 event_id 取一条 + 唯一性约束
#   (business_date, facility_id)     单日按门架聚合（Q1），可走 index-only
#   (plate_key, business_date)       去重计数 / 车辆轨迹按车牌查历史（Q2）
#   (facility_id, event_time)        抓拍列表 keyset 分页
index_ddl() {
  local schema="$1"
  if [[ "$PK_ONLY" == "1" ]]; then
    # 主键口径：PG 的主键 = NOT NULL + 唯一 btree 索引。直接 ADD PRIMARY KEY 由 PG
    # 建唯一索引（与 CREATE UNIQUE INDEX 物理成本相同），另外 3 棵非主键索引跳过。
    # 8 GiB cgroup 下 4 索引装不进 shared_buffers，只有单主键索引能跑完 1 亿行。
    echo "ALTER TABLE $schema.fact_capture ADD CONSTRAINT ${schema}_fact_capture_pkey PRIMARY KEY (event_id);"
    return
  fi
  # BRIN 只替日期那一棵：另外三棵各自对应点查/轨迹/分页，BRIN 替不了。
  # pages_per_range 用默认 128（约 1 MB 堆页 / 一个 range），不为了跑分调参——
  # 调小了索引变大、调大了裁剪变粗，两个方向都能"调出"好看的数字。
  local brin_sql="CREATE INDEX        idx_${schema}_date_brin       ON $schema.fact_capture USING brin (business_date);"
  local date_sql="CREATE INDEX        idx_${schema}_date_facility   ON $schema.fact_capture (business_date, facility_id);"

  if [[ "$BRIN" == "1" ]]; then
    if [[ "$INDEXES" == "1" ]]; then
      # 生产形态：3 个 btree + 1 个 BRIN
      cat <<SQL
CREATE UNIQUE INDEX idx_${schema}_event_id        ON $schema.fact_capture (event_id);
$brin_sql
CREATE INDEX        idx_${schema}_plate_date      ON $schema.fact_capture (plate_key, business_date);
CREATE INDEX        idx_${schema}_facility_time   ON $schema.fact_capture (facility_id, event_time);
SQL
    else
      # 隔离实验：只有 BRIN，量它自己的成本与收益
      echo "$brin_sql"
    fi
    return
  fi

  cat <<SQL
CREATE UNIQUE INDEX idx_${schema}_event_id        ON $schema.fact_capture (event_id);
$date_sql
CREATE INDEX        idx_${schema}_plate_date      ON $schema.fact_capture (plate_key, business_date);
CREATE INDEX        idx_${schema}_facility_time   ON $schema.fact_capture (facility_id, event_time);
SQL
}

# event_id 生成表达式：造数与 Q3 点查**必须共用**同一个函数。
# 旧脚本 Q3 写死 `'HG'||lpad(...)`，在 UUID 轮上查的是 0 行（27 号用 --skip-queries
# 绕开了），这是个现存缺陷。这里按模式统一产出，Q3 传 ROWS/2 即可命中一行。
# 公式与 28 号 §4.2 一致：UUIDv7 第 13 位 hex='7'、第 17 位 hex='8'，严格单调。
event_id_expr() {
  local g="$1"
  case "$ID_MODE" in
    seq-text)
      printf "'HG' || lpad((%s)::text, 22, '0')" "$g"
      ;;
    uuid-text)
      printf 'md5((%s)::text)::uuid::text' "$g"
      ;;
    uuidv7-text|uuidv7)
      local ms="(1793462400000 + ((${g})::bigint * ${SPAN_SEC} * 1000) / ${ROWS})"
      local hex="lpad(to_hex(${ms}),12,'0') || '7' || lpad(to_hex((${g}) % 4096),3,'0') || '8' || substr(md5((${g})::text),1,15)"
      local u="substr(${hex},1,8)||'-'||substr(${hex},9,4)||'-'||substr(${hex},13,4)||'-'||substr(${hex},17,4)||'-'||substr(${hex},21,12)"
      if [[ "$ID_MODE" == "uuidv7" ]]; then
        printf '(%s)::uuid' "$u"
      else
        printf '%s' "$u"
      fi
      ;;
    snowflake)
      local ms="(1793462400000 + ((${g})::bigint * ${SPAN_SEC} * 1000) / ${ROWS} - 1704067200000)"
      printf '%s' "((((${ms}) << 22) | (1::bigint << 12) | (((${g})::bigint) % 4096))::bigint)"
      ;;
  esac
}

# 生成 SQL：确定性（同 --rows 同内容），不依赖 random()
gen_sql() {
  local id_expr
  id_expr=$(event_id_expr "g")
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
# 注意：造数文件在**容器内**（$DATA_FILE 是容器路径），不要在宿主机上判断。
# 原条件写成 `[[ ! -s /tmp/bench_pg18.bin ]] || 容器内为 0`，前半段查的是宿主
# 路径、恒为真，结果每次跑批都重新造数——白白多花 6-7 分钟，而且日志里
# 只显示"生成数据文件"，看起来像是本该如此。只查容器内即可。
if [[ "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null || echo 0)" == "0" ]]; then
  say "-- 生成数据文件（不计入写入吞吐）"
  start=$(date +%s.%N)
  if ! "${PSQL[@]}" -c "$(gen_sql)" 2>&1 | tee -a "$LOG"; then
    # COPY TO 失败会留下**半截文件**；下一轮看到 size!=0 就"复用"它，
    # 灌进去的行数不足，吞吐看着正常、结论全错。必须删掉再退出。
    docker exec "$CONTAINER" rm -f "$DATA_FILE" 2>/dev/null || true
    say "FATAL: 造数失败，已删除半截文件 $DATA_FILE"
    exit 1
  fi
  end=$(date +%s.%N)
  gen_sec=$(echo "$end - $start" | bc)
  size=$(require_num "数据文件大小" "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null)")
  say "-- 生成耗时 ${gen_sec}s，文件 $((size / 1024 / 1024)) MiB，$((size / ROWS)) B/行（binary COPY）"
  # 造数记录也要带 -idx 后缀：否则带索引跑批会往**无索引那轮的原始证据**里
  # 追加一行，两个 run 的造数耗时混在一个文件里，分不清哪个属于哪轮。
  echo "gen_seconds=$gen_sec,file_bytes=$size" >>"$OUT_DIR/gen-$ROWS$SUFFIX.txt"
else
  size=$(require_num "数据文件大小" "$(docker exec "$CONTAINER" stat -c %s "$DATA_FILE" 2>/dev/null)")
  say "-- 复用已有数据文件：$((size / 1024 / 1024)) MiB"
fi

# 造数公式是 `(g/1000) % 2592000` 秒，**行数决定时间跨度**：
# 1 亿行只覆盖 1.16 天，100 万行只覆盖 17 分钟。跨度一小，"单日聚合"这类
# 带日期过滤的查询就没有选择性可言——曾经因此拿 `business_date='2026-11-15'`
# 去测 1 亿行的日聚合，而那天是 0 行，得出的"2,600×"是"扫全表返回空"的比值。
# 所以每次跑批都把实际跨度打出来，看数字前先看它。
span_sec=$SPAN_SEC
say "-- 数据时间跨度约 ${span_sec}s（≈ $(echo "scale=2; $span_sec / 86400" | bc) 天）；单日过滤的选择性 ≈ 1 天 / 该跨度"

# ---------------------------------------------------------------------------
# 1.5 索引增量实验（--index-ramp）
# ---------------------------------------------------------------------------
# 问题：4 个索引一起量，只知道"总共掉了 35 倍"，不知道**哪一个最贵**。
# 做法：同一张表，从无索引开始，每次**加一个索引**，再 TRUNCATE 重灌一遍计时。
# 每步只比上一步多一棵 B-tree，差值就是这棵树的边际写入代价。
#
# 顺序即生产顺序（event_id 幂等键 → 车牌轨迹 → 门架分页 → 日期聚合），
# 越靠后测到的代价越大（前面几棵也在维护），这是**刻意**的：
# 生产是逐步加索引，不是一次加满。
#
# 最后一步把日期 btree 换成 BRIN，直接对比"同样支撑 Q1，两棵树差多少"。
run_ramp() {
  local schema="$1" storage="$2" label="$3"
  local csv="$OUT_DIR/ramp-$ROWS.csv"
  [[ -f "$csv" ]] || echo "storage,step,index_added,indexes,index_bytes,index_build_s,copy_s,rows_per_sec" >"$csv"

  "${PSQL[@]}" -c "$(ddl "$schema" "$storage")" >>"$LOG" 2>&1 || { say "FATAL: 建表失败 $schema"; exit 1; }

  local step idx_sql b0 b1 sec rps nbytes icount
  for step in none event_id plate_date facility_time date_facility date_brin; do
    case "$step" in
      none)          idx_sql="" ;;
      event_id)      idx_sql="CREATE UNIQUE INDEX idx_${schema}_event_id ON $schema.fact_capture (event_id);" ;;
      plate_date)    idx_sql="CREATE INDEX idx_${schema}_plate_date ON $schema.fact_capture (plate_key, business_date);" ;;
      facility_time) idx_sql="CREATE INDEX idx_${schema}_facility_time ON $schema.fact_capture (facility_id, event_time);" ;;
      date_facility) idx_sql="CREATE INDEX idx_${schema}_date_facility ON $schema.fact_capture (business_date, facility_id);" ;;
      date_brin)
        # 换树：先拆 btree，再建 BRIN。citus_columnar 会拒绝非 btree 访问方法，
        # 这一步失败本身就是结论（列存上 BRIN 不可用），如实记进 CSV 后结束。
        idx_sql="DROP INDEX IF EXISTS ${schema}.idx_${schema}_date_facility;
CREATE INDEX idx_${schema}_date_brin ON $schema.fact_capture USING brin (business_date);"
        ;;
    esac

    b0=$(date +%s.%N)
    if [[ -n "$idx_sql" ]]; then
      if ! "${PSQL[@]}" -c "$idx_sql" >>"$LOG" 2>&1; then
        say "-- [$label] 步骤 $step：索引创建失败（见日志），记 unsupported 后结束该存储"
        echo "$label,$step,unsupported,,,," >>"$csv"
        return 0
      fi
    fi
    b1=$(date +%s.%N)

    "${PSQL[@]}" -c "TRUNCATE $schema.fact_capture" >>"$LOG" 2>&1
    "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1
    local t0 t1
    t0=$(date +%s.%N)
    "${PSQL[@]}" -c "COPY $schema.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
    t1=$(date +%s.%N)
    sec=$(echo "$t1 - $t0" | bc)
    rps=$(echo "scale=0; $ROWS / $sec" | bc)
    icount=$("${PSQL[@]}" -Atc "SELECT count(*) FROM pg_index WHERE indrelid='$schema.fact_capture'::regclass" 2>&1)
    nbytes=$("${PSQL[@]}" -Atc "SELECT coalesce(sum(pg_relation_size(indexrelid)),0) FROM pg_index WHERE indrelid='$schema.fact_capture'::regclass" 2>&1)

    say "-- [$label] ramp=$step 索引 $icount 个（$(printf '%s' "$nbytes" | awk '{printf "%.0f", $1/1024}') KiB）  COPY $(printf '%.3f' "$sec")s  ${rps} 行/s"
    echo "$label,$step,$step,$icount,$nbytes,$(echo "$b1 - $b0" | bc),$sec,$rps" >>"$csv"
  done
}

# ---------------------------------------------------------------------------
# 2. 写入 A/B
# ---------------------------------------------------------------------------
run_one() {
  local schema="$1" storage="$2" rep="$3" label="$4"
  "${PSQL[@]}" -c "$(ddl "$schema" "$storage")" >>"$LOG" 2>&1
  "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

  local t0 t1 sec rps bytes bpr lsn0 wal
  lsn0=$("${PSQL[@]}" -Atc "SELECT pg_current_wal_lsn()" 2>&1)
  t0=$(date +%s.%N)
  "${PSQL[@]}" -c "COPY $schema.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
  t1=$(date +%s.%N)
  sec=$(echo "$t1 - $t0" | bc)
  rps=$(echo "scale=0; $ROWS / $sec" | bc)
  bytes=$(require_num "表体积" "$("${PSQL[@]}" -Atc "SELECT pg_total_relation_size('$schema.fact_capture')" 2>&1)")
  bpr=$(echo "scale=1; $bytes / $ROWS" | bc)
  # WAL 量：COPY 前后的 LSN 差，是主键随机写放大的直接指标（索引页脏写会额外产生 WAL）
  wal=$(require_num "WAL 字节" "$("${PSQL[@]}" -Atc "SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '$lsn0'::pg_lsn)::bigint" 2>&1)")

  say "-- [$label r$rep] $(printf '%.3f' "$sec")s  ${rps} 行/s  $((bytes / 1024 / 1024)) MiB  ${bpr} B/行  WAL $((wal / 1024 / 1024)) MiB"
  echo "$ROWS,$label,$rep,$sec,$rps,$bytes,$bpr,0,0,$wal" >>"$CSV"
}

# 带索引的写入口径（与无索引那轮**不同**，这是刻意的）
#
# 问题"索引让写入吞吐掉多少"要测的是**往已有索引的表里灌数**——生产就是这样：
# 索引先存在，数据持续流入，每插一行维护 4 棵 B-tree。
#
# 而"COPY 完再 CREATE INDEX"测的是"批量导入 + 事后建索引"，那是离线回灌的形态，
# 不是在线写入。两者差异很大：前者是逐行维护，后者是排序批量构建。
#
# 所以带 --indexes 时流程是：
#   建表 → CREATE INDEX（测构建耗时，只做一次）→ 每轮 TRUNCATE（保留索引）→ COPY
# 索引只建一次，既省时间（16 次构建 → 2 次），口径也更贴近生产。
prepare_indexed() {
  local schema="$1" storage="$2" label="$3"
  "${PSQL[@]}" -c "$(ddl "$schema" "$storage")" >>"$LOG" 2>&1
  "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

  # 必须先灌数再建索引：在空表上 CREATE INDEX 只要 0.1s、体积 32KB，
  # 测出来的是"建了个空索引"，完全没有意义。这一步的 COPY 不计入写入口径
  # （它没有索引，属于"无索引写入"，与 §2 那轮同口径，不重复记账）。
  #
  # 但它的**耗时仍然要记**：这是同一台机器、同一份数据文件上的"无索引 COPY"，
  # 可以作为带索引写入的**同机对照**——跨机器/跨配置的基线不能直接比。
  say "-- [$label] 预热灌数（供建索引，不计入写入口径）"
  local p0 p1 psec
  p0=$(date +%s.%N)
  "${PSQL[@]}" -c "COPY $schema.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
  p1=$(date +%s.%N)
  psec=$(echo "$p1 - $p0" | bc)
  say "-- [$label] 预热灌数 $(printf '%.3f' "$psec")s  $(echo "scale=0; $ROWS / $psec" | bc) 行/s（无索引，冷盘）"
  echo "$label,$psec,$(echo "scale=0; $ROWS / $psec" | bc)" >>"$PWCSV"

  local it0 it1 idx_sql want got
  idx_sql=$(index_ddl "$schema")
  # 期望索引数 = DDL 里的 CREATE 行数（--pk-only 时是 ALTER TABLE ... ADD PRIMARY KEY）。
  # **必须校验**：
  # citus_columnar 对非 btree 访问方法会报 `unsupported access method`，
  # 而 psql 的退出码曾被忽略，于是"建索引失败"被记成"0.1 秒建了 0 MiB 索引"，
  # 后面照常跑完、照常出 CSV——一个完全无效的对照组看起来像成功的实验。
  want=$(printf '%s\n' "$idx_sql" | grep -cE '^(CREATE|ALTER TABLE)')
  it0=$(date +%s.%N)
  if ! "${PSQL[@]}" -c "$idx_sql" >>"$LOG" 2>&1; then
    say "FATAL: [$label] 索引创建失败（期望 $want 个），见 $LOG"
    exit 1
  fi
  it1=$(date +%s.%N)
  IDX_SEC=$(echo "$it1 - $it0" | bc)
  got=$(require_num "索引数量" "$("${PSQL[@]}" -Atc "
    SELECT count(*) FROM pg_index WHERE indrelid = '$schema.fact_capture'::regclass" 2>&1)")
  if [[ "$got" != "$want" ]]; then
    say "FATAL: [$label] 索引数量不符：期望 $want，实际 $got（DDL 静默失败？）"
    exit 1
  fi
  IDX_BYTES=$(require_num "索引体积" "$("${PSQL[@]}" -Atc "
    SELECT coalesce(sum(pg_relation_size(indexrelid)), 0)
    FROM pg_index WHERE indrelid = '$schema.fact_capture'::regclass" 2>&1)")
  # BRIN 在 1 亿行也只有几百 KB，用 MiB 取整会显示成 0——按量级换单位
  local human
  if   (( IDX_BYTES >= 1048576 )); then human="$((IDX_BYTES / 1024 / 1024)) MiB"
  elif (( IDX_BYTES >= 1024    )); then human="$((IDX_BYTES / 1024)) KiB"
  else                                 human="$IDX_BYTES B"
  fi
  say "-- [$label] 索引构建 $(printf '%.3f' "$IDX_SEC")s，索引体积 $human（$want 个）"
  echo "$label,$IDX_SEC,$IDX_BYTES" >>"$IDXCSV"
}

run_one_indexed() {
  local schema="$1" storage="$2" rep="$3" label="$4"
  # TRUNCATE 保留索引定义：清空数据但不重建索引，这正是"索引已存在"的形态。
  "${PSQL[@]}" -c "TRUNCATE $schema.fact_capture" >>"$LOG" 2>&1
  "${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

  local t0 t1 sec rps bytes bpr lsn0 wal
  lsn0=$("${PSQL[@]}" -Atc "SELECT pg_current_wal_lsn()" 2>&1)
  t0=$(date +%s.%N)
  "${PSQL[@]}" -c "COPY $schema.fact_capture FROM '$DATA_FILE' WITH (FORMAT binary)" >>"$LOG" 2>&1
  t1=$(date +%s.%N)
  sec=$(echo "$t1 - $t0" | bc)
  rps=$(echo "scale=0; $ROWS / $sec" | bc)
  # 带索引时 pg_total_relation_size 含索引体积，报告里要说明这一点
  bytes=$(require_num "表体积" "$("${PSQL[@]}" -Atc "SELECT pg_total_relation_size('$schema.fact_capture')" 2>&1)")
  bpr=$(echo "scale=1; $bytes / $ROWS" | bc)
  wal=$(require_num "WAL 字节" "$("${PSQL[@]}" -Atc "SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '$lsn0'::pg_lsn)::bigint" 2>&1)")

  say "-- [$label r$rep] $(printf '%.3f' "$sec")s  ${rps} 行/s  $((bytes / 1024 / 1024)) MiB（含索引）  ${bpr} B/行  WAL $((wal / 1024 / 1024)) MiB"
  echo "$ROWS,$label,$rep,$sec,$rps,$bytes,$bpr,$IDX_SEC,$IDX_BYTES,$wal" >>"$CSV"
}

# --only / --queries-only：带索引的 1 亿行跑批一轮就要 1 小时以上，中途要能
# 单独补某一侧、或跳过写入直接跑查询。缺了这两个开关，补一次数据就得重跑全流程。
if [[ "$RAMP" == "1" ]]; then
  if [[ "$ONLY" != "columnar" ]]; then run_ramp bench_heap "" heap; fi
  if [[ "$ONLY" != "heap" ]];     then run_ramp bench_col "USING columnar" columnar; fi
  say ""
  say "== 索引增量实验完成：$OUT_DIR/ramp-$ROWS.csv =="
  exit 0
fi
if [[ "$QUERIES_ONLY" != "1" && ( "$INDEXES" == "1" || "$BRIN" == "1" ) ]]; then
  # 只在文件不存在时写表头：支持"分两次跑"（先 heap、再 --only columnar 补列存），
  # 否则第二次运行会用 `>` 把第一次的索引构建记录清空。
  IDXCSV="$OUT_DIR/index-$ROWS$SUFFIX.csv"
  [[ -f "$IDXCSV" ]] || echo "storage,index_seconds,index_bytes" >"$IDXCSV"
  [[ -f "$PWCSV" ]] || echo "storage,seconds,rows_per_sec" >"$PWCSV"
  if [[ "$ONLY" != "columnar" ]]; then
    prepare_indexed bench_heap "" heap
    for rep in $(seq 1 "$REPS"); do
      run_one_indexed bench_heap "" "$rep" heap
    done
  fi
  if [[ "$ONLY" != "heap" ]]; then
    prepare_indexed bench_col "USING columnar" columnar
    for rep in $(seq 1 "$REPS"); do
      run_one_indexed bench_col "USING columnar" "$rep" columnar
    done
  fi
elif [[ "$QUERIES_ONLY" == "1" ]]; then
  say "-- 已指定 --queries-only：跳过写入，直接查现有表（表必须已灌满数据）"
else
  # 无索引分支也必须尊重 --only：否则 `--only heap` 会顺带把列存那张表
  # DROP 重建一遍，日志里多出一段 columnar 数字，读的人以为跑错了配置。
  if [[ "$ONLY" != "columnar" ]]; then
    for rep in $(seq 1 "$REPS"); do
      run_one bench_heap "" "$rep" heap
    done
  fi
  if [[ "$ONLY" != "heap" ]]; then
    for rep in $(seq 1 "$REPS"); do
      run_one bench_col "USING columnar" "$rep" columnar
    done
  fi
fi

# ---------------------------------------------------------------------------
# 3. 查询对比（两份表都在，数据相同）
# ---------------------------------------------------------------------------
say ""
if [[ "$SKIP_QUERIES" == "1" ]]; then
  # 只做"写入 A/B"的对照组时用：查询阶段要 40 分钟，且与写入结论无关。
  # 必须留下显式标记，否则日志看起来像"跑一半挂了"。
  say "-- 已指定 --skip-queries：跳过查询对比（本文件只有写入口径）"
  say "== 完成（仅写入） =="
  exit 0
fi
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
    echo "$label#$pass,$sec" >>"$QCSV"
  done
}

echo "query,seconds" >"$QCSV"

# 查询阶段前先显式 CHECKPOINT：大表 COPY（2500 万行就写 16–24 GiB WAL）结束后，
# 后台 checkpointer 还在刷十几 GiB 脏页，立刻跑 Q1/Q2 会把"刷盘 I/O"记到查询头上。
# 20261215 主键实验里同一句 count(DISTINCT) 两趟出现 2.2 s vs 256.7 s（100 倍抖动），
# 四档各撞一次、只是趟次不同——就是这个问题。CHECKPOINT 是同步的，返回即刷完。
"${PSQL[@]}" -c "CHECKPOINT" >>"$LOG" 2>&1

# Q1 的查询日期必须落在**有数据的区间内**，否则测的是"扫一个空日期"。
# 造数公式是 `(g/1000) % 2592000` 秒（30 天循环）：
#   1 亿行 → 覆盖 30 天，2026-11-15 有数据；
#   100 万行 → 只覆盖约 16 分钟，全落在 2026-11-01，2026-11-15 是 0 行。
# 冒烟时实测到这一点（0.141ms、rows=0.00），原脚本写死 11-15 会让低行数
# 档位的 Q1 变成"扫空表"，数字好看但没意义。这里按数据实际分布取中位日。
if [[ "$PK_ONLY" != "1" ]]; then
  Q1_DATE=$("${PSQL[@]}" -Atc "
    SELECT business_date FROM bench_heap.fact_capture
    GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1" 2>&1)
  Q1_DATE=$(require_num "Q1 日期（取不到说明表为空）" "$(echo "$Q1_DATE" | tr -d '-')")
  Q1_DATE="${Q1_DATE:0:4}-${Q1_DATE:4:2}-${Q1_DATE:6:2}"
  say "-- Q1 聚合日期取数据中行数最多的一天：$Q1_DATE"
else
  say "-- --pk-only：跳过 Q1/Q2（没有支撑索引，走全表扫描与主键无关），只跑 Q3 点查"
fi
# --only heap / --only columnar 时另一张表根本不存在，查询阶段必须跟着收窄。
# 曾经无条件跑两个 schema：--only 那轮的另一半会报"relation does not exist"，
# 而 query() 只是打个"取时间失败"就继续，日志看起来像跑完了、CSV 里少一半行。
QUERY_SCHEMAS=(bench_heap bench_col)
[[ "$ONLY" == "heap" ]]     && QUERY_SCHEMAS=(bench_heap)
[[ "$ONLY" == "columnar" ]] && QUERY_SCHEMAS=(bench_col)
# Q3 的谓词必须跟造数同一表达式（旧脚本写死顺序串，UUID 轮上查的是 0 行）
POINT_ID=$(event_id_expr "$((ROWS/2))")
for schema in "${QUERY_SCHEMAS[@]}"; do
  label=${schema#bench_}
  if [[ "$PK_ONLY" != "1" ]]; then
    # Q1 单日按门架聚合（Gold 5m 主题的典型形态）
    query "$schema" "$label:agg_1d" \
      "SELECT facility_id, count(*), sum(speed_kph) FROM $schema.fact_capture
       WHERE business_date = DATE '$Q1_DATE' GROUP BY 1"
    # Q2 全表去重计数（大屏"全省总流量"口径）
    query "$schema" "$label:count_distinct" \
      "SELECT count(DISTINCT plate_key) FROM $schema.fact_capture WHERE business_date BETWEEN DATE '2026-11-01' AND DATE '2026-11-07'"
  fi
  # Q3 点查（详情页）
  query "$schema" "$label:point" \
    "SELECT event_id, speed_kph FROM $schema.fact_capture WHERE event_id = $POINT_ID"
done

say ""
say "finished_at=$(date -Is)"

# 索引命中证据：带 --indexes 时把 Q1/Q3 的执行计划落盘。
# 只报"变快了"不够——要能指到"走了哪个索引、是不是 index-only"，
# 否则下次有人改 SQL 或换数据分布，快慢变化无法归因。
if [[ "$INDEXES" == "1" || "$BRIN" == "1" ]]; then
  say ""
  say "== 执行计划（索引命中证据） =="
  {
    # 只导出本轮真跑过的 schema：--only 时另一张表不存在，
    # 无条件 EXPLAIN 会往证据文件里写两段 "relation does not exist"。
    for _s in "${QUERY_SCHEMAS[@]}"; do
      _label=${_s#bench_}
      if [[ "$PK_ONLY" != "1" ]]; then
        echo "### $_label Q1 (agg_1d, date=$Q1_DATE)"
        "${PSQL[@]}" -c "EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
          SELECT facility_id, count(*), sum(speed_kph) FROM $_s.fact_capture
          WHERE business_date = DATE '$Q1_DATE' GROUP BY 1;" 2>&1
      fi
      echo "### $_label Q3 (point)"
      "${PSQL[@]}" -c "EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
        SELECT event_id, speed_kph FROM $_s.fact_capture
        WHERE event_id = $POINT_ID;" 2>&1
    done
  } >"$OUT_DIR/explain-$ROWS$SUFFIX.txt" 2>&1
  say "执行计划已写入 $OUT_DIR/explain-$ROWS$SUFFIX.txt"
  # 顺带确认索引确实建上了（数量 + unique 标记），而不是静默失败。
  # 用 pg_index/pg_class 直连而不是 pg_indexes：pg_indexes.indexname 是 text，
  # 拼 schema 前缀后 `::regclass` 会按 search_path 解析失败（冒烟实测报
  # `relation "idx_bench_heap_event_id" does not exist`）。
  "${PSQL[@]}" -Atc "
    SELECT n.nspname || '.' || c.relname || ' unique=' || i.indisunique || ' primary=' || i.indisprimary
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname LIKE 'bench\_%'
      AND c.relkind = 'i'
      AND EXISTS (SELECT 1 FROM pg_class t JOIN pg_namespace tn ON tn.oid = t.relnamespace
                  WHERE t.oid = i.indrelid AND tn.nspname = n.nspname AND t.relname = 'fact_capture')
    ORDER BY 1" 2>&1 | tee -a "$LOG"
fi

say "CSV: $CSV"
[[ "${KEEP:-0}" == "1" ]] || say "（保留两份表以便复核；清理：DROP SCHEMA bench_heap, bench_col CASCADE）"
