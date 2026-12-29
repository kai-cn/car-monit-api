#!/usr/bin/env bash
set -e
cd /tmp/install
curl -fL --retry 5 --retry-delay 2 -o kafka.tgz https://mirrors.tuna.tsinghua.edu.cn/apache/kafka/4.4.0/kafka_2.13-4.4.0.tgz && tar xzf kafka.tgz && echo KAFKA_OK > kafka.done &
p1=$!
curl -fL --retry 5 --retry-delay 2 -o flink.tgz https://mirrors.tuna.tsinghua.edu.cn/apache/flink/flink-2.2.2/flink-2.2.2-bin-scala_2.12.tgz && tar xzf flink.tgz && echo FLINK_OK > flink.done &
p2=$!
curl -fL --retry 5 --retry-delay 2 -o es.tgz https://mirrors.aliyun.com/elasticsearch/9.5.7/elasticsearch-9.5.7-linux-x86_64.tar.gz && tar xzf es.tgz && echo ES_OK > es.done &
p3=$!
wait $p1 $p2 $p3
echo ALL_OK > all.done
