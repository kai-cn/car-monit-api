#!/usr/bin/env bash
# 为 Flink 轨迹作业 E2E/压测准备 Redis 位置字典。
# 用法：bash scripts/flink/seed_redis.sh [redis-host] [redis-port]
set -euo pipefail

HOST="${1:-127.0.0.1}"
PORT="${2:-6379}"
CLI="redis-cli -h ${HOST} -p ${PORT}"

$CLI SET dev_post '[{"rawCode":"gantryip:36.1.1.1","standardCode":"G001","type":"gantry","name":"测试门架1","roadcode":"G60","roadname":"沪昆高速","sectioncode":"S001","sectionname":"测试路段","orgcode":"O001","orgname":"测试管理中心","pileNo":"K100+000","longitude":"116.100000","latitude":"28.100000"},{"rawCode":"gantry:G002","standardCode":"G002","type":"gantry","name":"测试门架2","roadcode":"G60","roadname":"沪昆高速","sectioncode":"S001","sectionname":"测试路段","orgcode":"O001","orgname":"测试管理中心","pileNo":"K130+000","longitude":"116.200000","latitude":"28.200000"},{"rawCode":"stationip:36.2.2.2","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","roadname":"沪昆高速","sectioncode":"S001","sectionname":"测试路段","tollcode":"T001","tollname":"测试收费站","orgcode":"O001","orgname":"测试管理中心","longitude":"116.300000","latitude":"28.300000"},{"rawCode":"station:T001","standardCode":"T001","type":"station","name":"测试收费站","roadcode":"G60","roadname":"沪昆高速","sectioncode":"S001","sectionname":"测试路段","tollcode":"T001","tollname":"测试收费站","orgcode":"O001","orgname":"测试管理中心","longitude":"116.300000","latitude":"28.300000"}]' >/dev/null

$CLI SET gantry_ip '[{"ip":"36.1.1.1","gantryCode":"G001","gantryName":"测试门架1","orgCode":"O001"}]' >/dev/null
$CLI SET station_ip '[{"ip":"36.2.2.2","tollCode":"T001","tollName":"测试收费站","orgCode":"O001"}]' >/dev/null

echo "Redis 字典已写入 ${HOST}:${PORT} (dev_post/gantry_ip/station_ip)"
