#!/usr/bin/env bash
set -e
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
export PATH="$JAVA_HOME/bin:$PATH"
cd /tmp/api-latest
echo "=== install unified-contract ==="
mvn -s /tmp/settings-central.xml -B -ntp -N install -DskipTests
mvn -s /tmp/settings-central.xml -B -ntp -pl unified-contract install -DskipTests
echo "=== build flink modules ==="
mvn -s /tmp/settings-central.xml -B -ntp -f car-monit-flink/pom.xml -pl flink-trail-simulator,flink-trail-tools,flink-trail-cdc,flink-trail-search-sync,flink-trail-archive,flink-trail-job -am package -DskipTests
echo "=== build api ==="
mvn -s /tmp/settings-central.xml -B -ntp -pl pro-business-api -am package -DskipTests
echo BUILD_ALL_OK
