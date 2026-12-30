#!/usr/bin/env bash
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SETTINGS="${SETTINGS:-/workspace/.local/settings-central.xml}"
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
cd "$ROOT"
echo "=== install unified-contract ==="
mvn -s "$SETTINGS" -B -ntp -N install -DskipTests
mvn -s "$SETTINGS" -B -ntp -pl unified-contract install -DskipTests
echo "=== build flink modules ==="
mvn -s "$SETTINGS" -B -ntp -f car-monit-flink/pom.xml -pl flink-trail-simulator,flink-trail-tools,flink-trail-cdc,flink-trail-search-sync,flink-trail-archive,flink-trail-job -am package -DskipTests
echo "=== build api ==="
mvn -s "$SETTINGS" -B -ntp -pl pro-business-api -am package -DskipTests
echo BUILD_ALL_OK
