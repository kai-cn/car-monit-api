#!/usr/bin/env bash
ES=http://127.0.0.1:9209

curl -s -X PUT "$ES/test_dsl" -H 'Content-Type: application/json' \
  -d '{"mappings":{"properties":{"snapshottime":{"type":"date","format":"yyyy-MM-dd HH:mm:ss"},"platenumber":{"type":"keyword"}}}}' >/dev/null

probe() {
  local label="$1" body="$2"
  echo "=== $label ==="
  curl -s "$ES/test_dsl/_search" -H 'Content-Type: application/json' -d "$body" | head -c 600
  echo
}

probe "candidate-1 range with format (array filter)" \
  '{"query":{"bool":{"filter":[{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss"}}}]}}}'

probe "candidate-2 bool.filter single object" \
  '{"query":{"bool":{"filter":{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss"}}}}}}'

probe "candidate-3 range with boost" \
  '{"query":{"bool":{"filter":[{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss","boost":1.0}}}]}}}'

probe "candidate-4 wildcard must" \
  '{"query":{"bool":{"filter":[{"range":{"snapshottime":{"gte":"2026-11-10 00:00:00","lte":"2026-12-11 00:00:00","format":"yyyy-MM-dd HH:mm:ss"}}}],"must":[{"wildcard":{"platenumber.keyword":"*FV948D*"}}]}}}'
