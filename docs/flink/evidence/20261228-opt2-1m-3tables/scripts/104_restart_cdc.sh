#!/usr/bin/env bash
# 重启 CDC（kafka-clients 3.9.1 修复 JsonConverter mkSet）并确认 slot 活跃、topic 建出来
set -uo pipefail
REPO=/mnt/d/work/IdeaProjects/car-monit-api
EV=$REPO/docs/flink/evidence/20261228-opt2-1m-3tables
JAVA=/usr/lib/jvm/java-21/bin/java
CDC_JAR=$REPO/car-monit-flink/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar
KAFKA=127.0.0.1:9092

echo '== stop old cdc =='
pkill -f 'flink-trail-cdc.*mode=cdc'
pkill -f 'flink-trail-cdc.*mode=outbox'
sleep 4
ps -ef | grep -c '[f]link-trail-cdc'

echo '== start cdc (cdc) =='
nohup "$JAVA" -Xmx2g -jar "$CDC_JAR" --mode=cdc \
  --bootstrap-servers="$KAFKA" \
  --jdbc-url="jdbc:postgresql://127.0.0.1:5433/traffic" \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 \
  --slot=car_monit_search_sync_v2 --publication=search_sync_v2_pub \
  --offset-file=/tmp/cdc-1m/offsets.dat --metrics-port=18081 \
  > "$EV/logs/11b-cdc-capture-restart.log" 2>&1 &
echo $! > /tmp/cdc-1m/capture.pid
sleep 15
grep -E '异常|Exception|运行模式|Started|启动' "$EV/logs/11b-cdc-capture-restart.log" | head -8

echo '== start outbox relay =='
nohup "$JAVA" -Xmx1g -jar "$CDC_JAR" --mode=outbox \
  --bootstrap-servers="$KAFKA" \
  --jdbc-url="jdbc:postgresql://127.0.0.1:5433/traffic" \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 --batch=200 \
  --metrics-port=18082 \
  > "$EV/logs/12b-outbox-relay-restart.log" 2>&1 &
echo $! > /tmp/cdc-1m/relay.pid
sleep 6
tail -2 "$EV/logs/12b-outbox-relay-restart.log"

echo '== slot / topics =='
docker exec cmt-pg18 psql -U postgres -d traffic -tAc "select slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)) from pg_replication_slots;"
docker exec kafka4.4 /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA" --list 2>/dev/null | sort
