#!/usr/bin/env bash
# 为 Flink 轨迹作业准备 Redis 位置字典（手工测试用；模拟器可自动 bootstrap）
set -euo pipefail
HOST="${1:-127.0.0.1}"; PORT="${2:-6379}"
CLI="redis-cli -h ${HOST} -p ${PORT}"
$CLI SET dev_post '[{"rawCode":"gantryip:36.1.1.1","standardCode":"G001","type":"gantry","name":"测试门架1","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K100+000","longitude":"116.1","latitude":"28.1"},{"rawCode":"gantry:G002","standardCode":"G002","type":"gantry","name":"测试门架2","roadcode":"G60","sectioncode":"S001","orgcode":"O001","pileNo":"K130+000","longitude":"116.2","latitude":"28.2"},{"rawCode":"stationip:36.2.2.2","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","sectioncode":"S001","tollcode":"T001","tollname":"测试收费站","orgcode":"O001","longitude":"116.3","latitude":"28.3"},{"rawCode":"station:T001","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","sectioncode":"S001","tollcode":"T001","tollname":"测试收费站","orgcode":"O001","longitude":"116.3","latitude":"28.3"}]' >/dev/null
$CLI SET gantry_ip '[{"ip":"36.1.1.1","gantryCode":"G001","gantryName":"测试门架1","orgCode":"O001"}]' >/dev/null
$CLI SET station_ip '[{"ip":"36.2.2.2","tollCode":"T001","tollName":"测试收费站","orgCode":"O001"}]' >/dev/null
echo "Redis 字典已写入 ${HOST}:${PORT}"
