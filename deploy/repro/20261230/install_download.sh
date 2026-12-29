#!/usr/bin/env bash
set -e
cd /tmp/install
curl -fL --retry 5 --retry-delay 2 -o kafka.tgz https://archive.apache.org/dist/kafka/4.4.0/kafka_2.13-4.4.0.tgz && tar xzf kafka.tgz && echo KAFKA_OK > kafka.done &
p1=$!
curl -fL --retry 5 --retry-delay 2 -o flink.tgz https://archive.apache.org/dist/flink/flink-2.2.1/flink-2.2.1-bin-scala_2.12.tgz && tar xzf flink.tgz && echo FLINK_OK > flink.done &
p2=$!
curl -fL --retry 5 --retry-delay 2 -o es.tgz https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-9.5.7-linux-x86_64.tar.gz && tar xzf es.tgz && echo ES_OK > es.done &
p3=$!
curl -fL --retry 5 --retry-delay 2 -o minio https://dl.min.io/server/minio/release/linux-amd64/minio && chmod +x minio && echo MINIO_OK > minio.done &
p4=$!
wait $p1 $p2 $p3 $p4
echo ALL_OK > all.done
