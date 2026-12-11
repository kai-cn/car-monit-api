#!/usr/bin/env bash
ES=http://127.0.0.1:9209

probe() {
  local label="$1" body="$2"
  echo "=== $label ==="
  curl -s "$ES/test_dsl/_search" -H 'Content-Type: application/json' -d "$body" | head -c 700
  echo
}

# HLRC 7.17 原样输出 —— 预期失败
probe "HLRC-7.17-raw (from/to/include_lower + wildcard.wildcard)" \
  '{"query":{"bool":{"must":[{"wildcard":{"platenumber.keyword":{"wildcard":"*FV948D*","boost":1.0}}}],"filter":[{"range":{"snapshottime":{"from":"2026-11-10 00:00:00","to":"2026-12-11 00:00:00","include_lower":true,"include_upper":true,"format":"yyyy-MM-dd HH:mm:ss","boost":1.0}}}],"adjust_pure_negative":true,"boost":1.0}}}'

# 仅修 range: from/to -> gte/lte
probe "fix-range-only" \
  '{"query":{"bool":{"must":[{"wildcard":{"platenumber.keyword":{"wildcard":"*FV948D*","boost":1.0}}}],"filter":[{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss","boost":1.0}}}],"adjust_pure_negative":true,"boost":1.0}}}'

# 仅修 wildcard: value 字符串形式
probe "fix-wildcard-only" \
  '{"query":{"bool":{"must":[{"wildcard":{"platenumber.keyword":{"value":"*FV948D*","boost":1.0}}}],"filter":[{"range":{"snapshottime":{"from":"2026-11-10 00:00:00","to":"2026-12-11 00:00:00","include_lower":true,"include_upper":true,"format":"yyyy-MM-dd HH:mm:ss","boost":1.0}}}],"adjust_pure_negative":true,"boost":1.0}}}'

# 两处都修
probe "fix-both" \
  '{"query":{"bool":{"must":[{"wildcard":{"platenumber.keyword":{"value":"*FV948D*","boost":1.0}}}],"filter":[{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss","boost":1.0}}}],"adjust_pure_negative":true,"boost":1.0}}}'
