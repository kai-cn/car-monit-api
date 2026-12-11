#!/usr/bin/env bash
BASE=http://127.0.0.1:9902
S=$(python3 -c "import urllib.parse;print(urllib.parse.quote('2026-11-10 00:00:00'))")
E=$(python3 -c "import urllib.parse;print(urllib.parse.quote('2026-12-11 00:00:00'))")
PLATE=$(python3 -c "import urllib.parse;print(urllib.parse.quote('赣FV948D'))")

probe() {
  local label="$1" url="$2"
  echo "=== $label ==="
  local resp
  resp=$(curl -sS --max-time 30 "${url}" 2>/dev/null)
  if echo "$resp" | grep -q "x_content_parse_exception\|failed to parse field \[filter\]\|range] query does not support"; then
    echo "❌ DSL 仍不兼容:"
    echo "$resp" | head -c 400
  else
    echo "✅ 无 DSL 解析错误"
    echo "$resp" | head -c 400
  fi
  echo
}

probe "snapshot_list (exact plate)" "$BASE/base/snapshotflow/list?pageNum=1&pageSize=10&applyTime1=$S&applyTime2=$E&platenumber=$PLATE"
probe "carTrackQueryByCarNo (V3)" "$BASE/base/sysutil/carTrackQueryByCarNo?carNo=$PLATE&applyTime1=$S&applyTime2=$E&pageNum=1&pageSize=10"
probe "api/v1/large carTrack" "$BASE/api/v1/large/carTrackQueryByCarNo?carNo=$PLATE&startTime=$S&endTime=$E&pageNum=1&pageSize=10"
probe "api/v1/large stats/group" "$BASE/api/v1/large/stats/group?type=snapshot&startTime=$S&endTime=$E&groupBy=orgname&topN=10"
