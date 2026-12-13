#!/usr/bin/env bash
# 提交 Bronze 归档作业到本地 Flink 集群。
#   ./submit-archive.sh [并行度]
set -u
export JAVA_HOME=/opt/jdk-21.0.13.1+2
export PATH="$JAVA_HOME/bin:$PATH"
source /workspace/e2e/keys.env

P="${1:-2}"
JAR=/workspace/repo/car-monit-flink/flink-trail-archive/target/flink-trail-archive-1.0.0.jar
FLINK=/workspace/infra/flink/bin/flink

S3PROPS='{"s3.endpoint":"http://127.0.0.1:9000","s3.path-style-access":"true","s3.access-key-id":"lakeadmin","s3.secret-access-key":"lakeadmin123","client.region":"us-east-1"}'

"$FLINK" run -d -p "$P" \
  -c com.ruoyi.flink.archive.ArchiveJob "$JAR" \
  --kafka.bootstrap 127.0.0.1:9092 \
  --kafka.topic device-raw-data \
  --kafka.group flink-trail-archive-v1 \
  --kafka.offset-reset earliest \
  --catalog.type rest \
  --catalog.uri http://127.0.0.1:8181 \
  --catalog.warehouse s3://lake/warehouse \
  --catalog.properties "$S3PROPS" \
  --crypto.aes.keys "{\"v1\":\"hex:$AES\"}" --crypto.aes.active v1 \
  --crypto.plate.keys "{\"v1\":\"hex:$PLATE\"}" --crypto.plate.active v1 \
  --registry.path /workspace/repo/docs/unified-platform/appendix/D-来源注册表.json \
  --checkpoint.interval-ms 30000 \
  --write.target-file-size-bytes 134217728 \
  --dedupe.max-entries 200000 \
  --dedupe.ttl-seconds 3600
