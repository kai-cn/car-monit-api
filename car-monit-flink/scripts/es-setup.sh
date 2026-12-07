#!/usr/bin/env bash
# ============================================================================
# ES 初始化：安装 v2 模板 → 建月索引 → 建 v2 读别名 + 兼容旧别名 → 可选回填。
#
# 用法：
#   ./scripts/es-setup.sh --es=http://127.0.0.1:9200 --months=4
#   ./scripts/es-setup.sh --backfill --from=2026-11-30 --to=2026-12-07 --table=snapshot
#
# 说明：
#   - v2 索引由 Flink outbox / es-backfill 写入，前缀 snapshot-flow-v2 / fee-records-v2 / trail-fitting-v2；
#   - API 的 V3 路径读 *-v2-read；旧 /base/* 路径读 snapshot-flow-read / fee-records-read，
#     因此这里同时建两套别名（这是当前代码两套命名并存的兼容层，见报告 BUG-04）。
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ES="http://127.0.0.1:9200"
MONTHS=4
BACKFILL=0
FROM=""; TO=""; TABLE="all"
for arg in "$@"; do
  case "$arg" in
    --es=*) ES="${arg#*=}" ;;
    --months=*) MONTHS="${arg#*=}" ;;
    --backfill) BACKFILL=1 ;;
    --from=*) FROM="${arg#*=}" ;;
    --to=*) TO="${arg#*=}" ;;
    --table=*) TABLE="${arg#*=}" ;;
  esac
done

JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
if [[ ! -f "${JAR}" ]]; then
  echo "[es-setup] missing ${JAR}, run mvn package first" >&2
  exit 2
fi

echo "[es-setup] install templates + indices (${MONTHS} months) at ${ES}"
java -Xmx512m -jar "${JAR}" es-admin --es "${ES}" --templates "${ROOT}/deploy/es" --months "${MONTHS}"

# 等待索引可见
for i in $(seq 1 30); do
  curl -fsS "${ES}/_cluster/health?wait_for_status=yellow&timeout=2s" >/dev/null && break
  sleep 1
done

# 旧路径别名（snapshot-flow-read / fee-records-read / trail-fitting-read）→ v2 月索引
echo "[es-setup] create compatibility aliases"
python3 - "$ES" <<'PY'
import json, sys, urllib.request
es = sys.argv[1].rstrip('/')
def req(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(es + path, data=data, method=method,
                               headers={'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(r) as resp:
            return json.loads(resp.read() or b'{}')
    except Exception as e:
        print('WARN', method, path, e)
        return {}
indices = req('GET', '/_cat/indices?format=json&h=index') or []
names = [x['index'] for x in indices if not x['index'].startswith('.')]
pairs = [('snapshot-flow-v2-', 'snapshot-flow-read'),
         ('fee-records-v2-', 'fee-records-read'),
         ('trail-fitting-v2-', 'trail-fitting-read')]
for prefix, alias in pairs:
    targets = [n for n in names if n.startswith(prefix)]
    if not targets:
        print('WARN no index for', prefix)
        continue
    actions = [{'add': {'index': n, 'alias': alias}} for n in targets]
    print(alias, '<-', len(targets), 'indices')
    req('POST', '/_aliases', {'actions': actions})

# 写别名：只指向当月索引（is_write_index=true），与 API TrafficTable.writeAlias()
# 的 *-v2-write 命名一致；月初切换后需重跑本脚本或由同步链路 pointWriteAliasTo 维护
import re
write_pairs = [('snapshot-flow-v2-', 'snapshot-flow-v2-write'),
               ('fee-records-v2-', 'fee-records-v2-write'),
               ('trail-fitting-v2-', 'trail-fitting-v2-write')]
for prefix, alias in write_pairs:
    current = sorted([n for n in names if n.startswith(prefix) and re.search(r'\d{6}$', n)])
    if not current:
        print('WARN no index for', prefix)
        continue
    newest = current[-1]  # 月索引名以 yyyyMM 结尾，取最新月
    req('POST', '/_aliases', {'actions': [
        {'remove': {'index': '*', 'alias': alias}},
        {'add': {'index': newest, 'alias': alias, 'is_write_index': True}}]})
    print(alias, '->', newest)
PY

if [[ "${BACKFILL}" == "1" ]]; then
  : "${FROM:?--from required with --backfill}"
  : "${TO:?--to required with --backfill}"
  echo "[es-setup] backfill table=${TABLE} [${FROM}, ${TO})"
  java -Xmx700m -jar "${JAR}" es-backfill \
    --es="${ES}" \
    --jdbc-url="jdbc:postgresql://${PGHOST:-127.0.0.1}:${PGPORT:-5432}/${PGDATABASE:-ruoyi}?currentSchema=${PGSCHEMA:-jl_data01}" \
    --jdbc-user="${PGUSER:-gaussdb}" --jdbc-password="${PGPASSWORD:-gaussdb}" \
    --schema="${PGSCHEMA:-jl_data01}" --table="${TABLE}" --from="${FROM}" --to="${TO}" \
    --batch=2000
fi

echo "[es-setup] done"
