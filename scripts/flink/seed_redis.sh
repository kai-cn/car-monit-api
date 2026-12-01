#!/usr/bin/env bash
# 本地 E2E 位置字典初始化（与 load_host 测试使用的字典一致）。
set -euo pipefail
REDIS="${REDIS_CLI:-redis-cli}"
HOST="${REDIS_HOST:-127.0.0.1}"
PORT="${REDIS_PORT:-6379}"

"${REDIS}" -h "${HOST}" -p "${PORT}" SET dev_post '[
 {"rawCode":"gantryip:36.1.1.1","standardCode":"G001","type":"gantry","name":"测试门架1","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K100+000","longitude":"116.1","latitude":"28.1"},
 {"rawCode":"gantry:G002","standardCode":"G002","type":"gantry","name":"测试门架2","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K130+000","longitude":"116.2","latitude":"28.2"},
 {"rawCode":"stationip:36.2.2.2","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K160+000","longitude":"116.3","latitude":"28.3"},
 {"rawCode":"station:T001","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K160+000","longitude":"116.3","latitude":"28.3"}]' >/dev/null

"${REDIS}" -h "${HOST}" -p "${PORT}" SET gantry_ip \
  '[{"ip":"36.1.1.1","gantryCode":"G001","gantryName":"测试门架1","orgCode":"O001"}]' >/dev/null
"${REDIS}" -h "${HOST}" -p "${PORT}" SET station_ip \
  '[{"ip":"36.2.2.2","tollCode":"T001","tollName":"测试收费站","orgCode":"O001"}]' >/dev/null

echo "[seed] Redis 字典已写入 ${HOST}:${PORT}"
