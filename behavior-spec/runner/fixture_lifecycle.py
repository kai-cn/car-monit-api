#!/usr/bin/env python3
"""在受保护的隔离环境中执行经审批的合成 Fixture 生命周期。"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
VALIDATOR_PATH = Path(__file__).with_name("validate_fixture.py")
SPEC = importlib.util.spec_from_file_location("validate_fixture", VALIDATOR_PATH)
validator = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(validator)

SYSTEM_ENV = {
    "gaussdb": "BEHAVIOR_SPEC_FIXTURE_GAUSSDB_DSN",
    "postgresql": "BEHAVIOR_SPEC_FIXTURE_POSTGRESQL_DSN",
    "mysql": "BEHAVIOR_SPEC_FIXTURE_MYSQL_DSN",
    "redis": "BEHAVIOR_SPEC_FIXTURE_REDIS_URL",
    "elasticsearch": "BEHAVIOR_SPEC_FIXTURE_ELASTICSEARCH_URL",
    "kafka": "BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS",
}
DB_SYSTEMS = {"gaussdb", "postgresql", "mysql"}
SAFE_DOC_ID = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


def load_sql_statements(script: Path) -> list[str]:
    """解析普通 SQL 语句；拒绝依赖交互式客户端的指令。"""
    content = script.read_text(encoding="utf-8")
    if not content.strip():
        raise ValueError("fixture lifecycle SQL script is empty")
    if re.search(r"(?im)^\\(?:connect|include|i|copy)\b|^\s*DELIMITER\s+", content):
        raise ValueError("psql/mysql client directives are not supported")
    try:
        import sqlparse
    except ImportError:
        raise ValueError("sqlparse dependency is required for fixture lifecycle") from None
    statements = [item.strip() for item in sqlparse.split(content) if item.strip()]
    if not statements:
        raise ValueError("fixture lifecycle SQL script has no executable statements")
    return statements


def load_json_plan(script: Path, system: str, fixture_id: str) -> dict[str, Any]:
    """加载受限 JSON 操作计划；不执行脚本代码或任意命令。"""
    try:
        plan = json.loads(script.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        raise ValueError("cannot read valid JSON fixture operation plan") from None
    if not isinstance(plan, dict) or set(plan) != {"schema_version", "system", "operations"}:
        raise ValueError("fixture operation plan has unsupported fields")
    if plan["schema_version"] != "1.0.0" or plan["system"] != system or not isinstance(plan["operations"], list):
        raise ValueError("fixture operation plan version/system/operations is invalid")
    operations = plan["operations"]
    if not operations:
        raise ValueError("fixture operation plan must contain operations")
    if system == "redis":
        prefix = f"behavior_spec:{fixture_id}:"
        for item in operations:
            if not isinstance(item, dict):
                raise ValueError("Redis operation must be an object")
            if item.get("op") == "set":
                if set(item) != {"op", "key", "value", "ttl_seconds"}:
                    raise ValueError("Redis set operation has unsupported fields")
                if not isinstance(item["key"], str) or not item["key"].startswith(prefix):
                    raise ValueError("Redis keys must stay inside the exact Fixture namespace")
                if not isinstance(item["value"], str) or not isinstance(item["ttl_seconds"], int) or isinstance(item["ttl_seconds"], bool) or item["ttl_seconds"] <= 0:
                    raise ValueError("Redis set requires a string value and positive TTL")
            elif item.get("op") == "delete":
                if set(item) != {"op", "key"} or not isinstance(item.get("key"), str) or not item["key"].startswith(prefix):
                    raise ValueError("Redis delete must target an exact key in the Fixture namespace")
            else:
                raise ValueError("unsupported Redis lifecycle operation")
    elif system == "elasticsearch":
        expected_index = f"behavior-spec-{fixture_id}"
        for item in operations:
            if not isinstance(item, dict):
                raise ValueError("Elasticsearch operation must be an object")
            if item.get("op") == "create_index":
                if set(item) != {"op", "index"} or item["index"] != expected_index:
                    raise ValueError("Elasticsearch create_index must target the exact Fixture index")
            elif item.get("op") == "index_document":
                if set(item) != {"op", "index", "doc_id", "document"} or item["index"] != expected_index:
                    raise ValueError("Elasticsearch index_document must target the exact Fixture index")
                if not isinstance(item["doc_id"], str) or not SAFE_DOC_ID.fullmatch(item["doc_id"]):
                    raise ValueError("Elasticsearch doc_id is invalid")
                if not isinstance(item["document"], dict) or item["document"].get("fixture_id") != fixture_id:
                    raise ValueError("Elasticsearch document must carry the exact fixture_id")
            elif item.get("op") == "delete_index":
                if set(item) != {"op", "index"} or item["index"] != expected_index:
                    raise ValueError("Elasticsearch delete_index must target the exact Fixture index")
            else:
                raise ValueError("unsupported Elasticsearch lifecycle operation")
    elif system == "kafka":
        expected_topic = f"behavior-spec-{fixture_id}"
        for item in operations:
            if not isinstance(item, dict):
                raise ValueError("Kafka operation must be an object")
            if item.get("op") == "create_topic":
                if set(item) != {"op", "topic", "partitions", "replication_factor"} or item["topic"] != expected_topic:
                    raise ValueError("Kafka create_topic must target the exact Fixture topic")
                if not isinstance(item["partitions"], int) or isinstance(item["partitions"], bool) or not 1 <= item["partitions"] <= 16:
                    raise ValueError("Kafka partitions must be between 1 and 16")
                if not isinstance(item["replication_factor"], int) or isinstance(item["replication_factor"], bool) or not 1 <= item["replication_factor"] <= 3:
                    raise ValueError("Kafka replication_factor must be between 1 and 3")
            elif item.get("op") == "produce":
                if set(item) != {"op", "topic", "key", "value"} or item["topic"] != expected_topic:
                    raise ValueError("Kafka produce must target the exact Fixture topic")
                if not isinstance(item["key"], str) or not item["key"].startswith(f"behavior-spec:{fixture_id}:"):
                    raise ValueError("Kafka message key must stay inside the exact Fixture namespace")
                if not isinstance(item["value"], dict) or item["value"].get("fixture_id") != fixture_id:
                    raise ValueError("Kafka message value must be a synthetic object carrying fixture_id")
            elif item.get("op") == "delete_topic":
                if set(item) != {"op", "topic"} or item["topic"] != expected_topic:
                    raise ValueError("Kafka delete_topic must target the exact Fixture topic")
            else:
                raise ValueError("unsupported Kafka lifecycle operation")
    return plan


def connect_database(system: str, dsn: str):
    """连接专用数据库；调用方负责事务和连接关闭。"""
    if system in ("gaussdb", "postgresql"):
        import psycopg
        return psycopg.connect(dsn, connect_timeout=10)
    if system == "mysql":
        import pymysql
        from urllib.parse import urlsplit, unquote
        parsed = urlsplit(dsn)
        if parsed.scheme not in ("mysql", "mysql+pymysql") or not parsed.hostname or not parsed.path:
            raise ValueError("MySQL DSN must use mysql://user:password@host:port/database")
        return pymysql.connect(
            host=parsed.hostname, port=parsed.port or 3306,
            user=unquote(parsed.username or ""), password=unquote(parsed.password or ""),
            database=parsed.path.lstrip("/"), connect_timeout=10,
            charset="utf8mb4", autocommit=False,
        )
    raise ValueError("unsupported database lifecycle system")


def _verified_script(manifest: dict[str, Any], system: str, phase: str, repo_root: Path) -> Path:
    """按系统选择脚本并在连接前验证路径、扩展名和哈希。"""
    field = "setup" if phase == "setup" else "teardown"
    adapters = manifest.get("lifecycle_adapters")
    config = adapters[system] if isinstance(adapters, dict) else manifest
    script = validator.safe_script_path(config.get(field), repo_root, f"{system}.{field}")
    expected_suffix = ".sql" if system in DB_SYSTEMS else ".json"
    if script.suffix.lower() != expected_suffix:
        raise ValueError(f"{system}.{field} must reference a {expected_suffix} file")
    expected_hash = config.get(field + "_sha256")
    if hashlib.sha256(script.read_bytes()).hexdigest() != expected_hash:
        raise ValueError(f"{system}.{field} script SHA-256 does not match the manifest")
    return script


def _prepare_system(manifest: dict[str, Any], system: str, repo_root: Path) -> dict[str, Any]:
    """解析并校验该系统的 setup/teardown 全部计划，不建立网络连接。"""
    setup_path = _verified_script(manifest, system, "setup", repo_root)
    teardown_path = _verified_script(manifest, system, "teardown", repo_root)
    prepared = {"setup_path": setup_path, "teardown_path": teardown_path}
    if system in DB_SYSTEMS:
        prepared["setup_statements"] = load_sql_statements(setup_path)
        prepared["teardown_statements"] = load_sql_statements(teardown_path)
    else:
        setup_plan = load_json_plan(setup_path, system, manifest["fixture_id"])
        teardown_plan = load_json_plan(teardown_path, system, manifest["fixture_id"])
        _validate_plan_pair(system, setup_plan, teardown_plan)
        if system == "redis":
            if any(item["op"] != "set" for item in setup_plan["operations"]) or any(item["op"] != "delete" for item in teardown_plan["operations"]):
                raise ValueError("Redis setup must contain only set operations and teardown only delete operations")
        elif system == "elasticsearch":
            if setup_plan["operations"][0]["op"] != "create_index" or any(item["op"] != "index_document" for item in setup_plan["operations"][1:]):
                raise ValueError("Elasticsearch setup must create one index before indexing documents")
            if len(teardown_plan["operations"]) != 1 or teardown_plan["operations"][0]["op"] != "delete_index":
                raise ValueError("Elasticsearch teardown must contain exactly one delete_index operation")
        elif system == "kafka":
            if setup_plan["operations"][0]["op"] != "create_topic" or any(item["op"] != "produce" for item in setup_plan["operations"][1:]):
                raise ValueError("Kafka setup must create one topic before producing messages")
            if len(teardown_plan["operations"]) != 1 or teardown_plan["operations"][0]["op"] != "delete_topic":
                raise ValueError("Kafka teardown must contain exactly one delete_topic operation")
        prepared["setup_plan"] = setup_plan
        prepared["teardown_plan"] = teardown_plan
    return prepared


def _preflight_system(system: str, dsn: str) -> None:
    """在任何 Fixture 变更前验证每个系统的连接可用性。"""
    if system in DB_SYSTEMS:
        connection = connect_database(system, dsn)
        try:
            with connection.cursor() as cursor:
                cursor.execute("SELECT 1")
            connection.rollback()
        finally:
            connection.close()
    elif system == "redis":
        import redis
        client = redis.Redis.from_url(dsn, socket_connect_timeout=10, socket_timeout=10)
        try:
            client.ping()
        finally:
            client.close()
    elif system == "elasticsearch":
        from elasticsearch import Elasticsearch
        client = Elasticsearch([dsn], request_timeout=10, max_retries=0, retry_on_timeout=False)
        try:
            if not client.ping():
                raise RuntimeError("Elasticsearch health preflight failed")
        finally:
            client.close()
    elif system == "kafka":
        from confluent_kafka.admin import AdminClient
        admin = AdminClient({"bootstrap.servers": dsn})
        admin.list_topics(timeout=10)


def _execute_system(system: str, dsn: str, prepared: dict[str, Any], phase: str) -> int:
    if system in DB_SYSTEMS:
        return _run_database(system, dsn, prepared["setup_statements"] if phase == "setup" else prepared["teardown_statements"])
    plan = prepared["setup_plan"] if phase == "setup" else prepared["teardown_plan"]
    if system == "redis":
        return _run_redis(dsn, plan, phase)
    if system == "elasticsearch":
        return _run_elasticsearch(dsn, plan, phase)
    if system == "kafka":
        return _run_kafka(dsn, plan, phase)
    raise ValueError("unsupported fixture lifecycle system")

def _validate_plan_pair(system: str, setup: dict[str, Any], teardown: dict[str, Any]) -> None:
    """确保 setup 创建的资源与 teardown 清理的资源集合完全一致。"""
    if system == "redis":
        created = [item["key"] for item in setup["operations"] if item["op"] == "set"]
        deleted = [item["key"] for item in teardown["operations"] if item["op"] == "delete"]
        if len(created) != len(set(created)) or len(deleted) != len(set(deleted)) or set(created) != set(deleted):
            raise ValueError("Redis setup keys and teardown keys must match exactly without duplicates")
    elif system == "elasticsearch":
        creates = [item["index"] for item in setup["operations"] if item["op"] == "create_index"]
        deletes = [item["index"] for item in teardown["operations"] if item["op"] == "delete_index"]
        if len(creates) != 1 or len(deletes) != 1 or deletes[0] != creates[0]:
            raise ValueError("Elasticsearch setup must create exactly the index that teardown deletes")
        if setup["operations"][0].get("op") != "create_index":
            raise ValueError("Elasticsearch setup must create its index before indexing documents")
        if not any(item["op"] == "index_document" for item in setup["operations"]):
            raise ValueError("Elasticsearch setup must index at least one synthetic document")
    elif system == "kafka":
        created = [item["topic"] for item in setup["operations"] if item["op"] == "create_topic"]
        deleted = [item["topic"] for item in teardown["operations"] if item["op"] == "delete_topic"]
        if len(created) != 1 or len(deleted) != 1 or created[0] != deleted[0]:
            raise ValueError("Kafka setup must create exactly the topic that teardown deletes")
        if setup["operations"][0]["op"] != "create_topic" or any(item["op"] != "produce" for item in setup["operations"][1:]):
            raise ValueError("Kafka setup must create one topic before producing synthetic messages")
        if not any(item["op"] == "produce" for item in setup["operations"]):
            raise ValueError("Kafka setup must produce at least one synthetic message")


def _run_database(system: str, dsn: str, statements: list[str]) -> int:
    """执行预检阶段已解析并校验哈希的 SQL 语句，避免连接后重新读取脚本。"""
    connection = connect_database(system, dsn)
    try:
        with connection.cursor() as cursor:
            for statement in statements:
                cursor.execute(statement)
        connection.commit()
    except Exception as exc:
        try:
            connection.rollback()
        finally:
            connection.close()
        raise RuntimeError(f"database lifecycle failed ({type(exc).__name__}); details suppressed") from None
    else:
        connection.close()
    return len(statements)


def _run_redis(dsn: str, plan: dict[str, Any], phase: str) -> int:
    import redis
    client = redis.Redis.from_url(dsn, socket_connect_timeout=10, socket_timeout=10)
    try:
        client.ping()
        for item in plan["operations"]:
            if phase == "setup":
                client.set(item["key"], item["value"], ex=item["ttl_seconds"])
            else:
                if client.delete(item["key"]) != 1:
                    raise RuntimeError("Redis teardown did not delete exactly one Fixture key")
    finally:
        client.close()
    return len(plan["operations"])


def _run_elasticsearch(dsn: str, plan: dict[str, Any], phase: str) -> int:
    from elasticsearch import Elasticsearch
    client = Elasticsearch([dsn], request_timeout=10, max_retries=0, retry_on_timeout=False)
    try:
        if not client.ping():
            raise RuntimeError("Elasticsearch health preflight failed")
        for item in plan["operations"]:
            if phase == "setup" and item["op"] == "create_index":
                client.indices.create(index=item["index"])
            elif phase == "setup" and item["op"] == "index_document":
                client.index(index=item["index"], id=item["doc_id"], body=item["document"], refresh=True)
            elif phase == "teardown":
                client.indices.delete(index=item["index"])
    finally:
        client.close()
    return len(plan["operations"])


def _run_kafka(bootstrap_servers: str, plan: dict[str, Any], phase: str) -> int:
    """仅创建/投递合成消息或删除专属 topic；不消费消息、不提交 offset。"""
    from confluent_kafka import Producer
    from confluent_kafka.admin import AdminClient, NewTopic
    admin = AdminClient({"bootstrap.servers": bootstrap_servers})
    admin.list_topics(timeout=10)
    if phase == "setup":
        create = plan["operations"][0]
        topic = NewTopic(create["topic"], num_partitions=create["partitions"],
                         replication_factor=create["replication_factor"])
        admin.create_topics([topic], request_timeout=15)[create["topic"]].result(timeout=20)
        producer = Producer({"bootstrap.servers": bootstrap_servers})
        delivery_errors = []
        for item in plan["operations"][1:]:
            producer.produce(
                item["topic"], key=item["key"].encode("utf-8"),
                value=json.dumps(item["value"], ensure_ascii=False, separators=(",", ":")).encode("utf-8"),
                on_delivery=lambda error, message: delivery_errors.append(error) if error else None
            )
        remaining = producer.flush(15)
        if remaining or delivery_errors:
            raise RuntimeError("Kafka synthetic message delivery was incomplete")
    else:
        topic = plan["operations"][0]["topic"]
        admin.delete_topics([topic], operation_timeout=15)[topic].result(timeout=20)
    return len(plan["operations"])


def run_phase(manifest: dict[str, Any], phase: str, repo_root: Path,
              confirm_fixture_id: str, expected_environment: str) -> int:
    """先全量预检所有系统，再按依赖顺序执行 Fixture 生命周期。"""
    errors = validator.validate_manifest(manifest, repo_root)
    if errors:
        raise ValueError("invalid fixture manifest: " + "; ".join(errors))
    if manifest["fixture_id"] != confirm_fixture_id:
        raise ValueError("--confirm-fixture-id does not exactly match manifest fixture_id")
    if manifest["environment"] != expected_environment:
        raise ValueError("manifest environment does not match --expected-environment")
    if os.environ.get("BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID") != expected_environment:
        raise ValueError("protected environment id does not match --expected-environment")
    if os.environ.get("BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE") != manifest["fixture_id"]:
        raise ValueError("protected lifecycle approval secret must equal the exact fixture_id")
    systems = [item for item in manifest["systems"] if item != "http"]
    if not systems or any(system not in SYSTEM_ENV for system in systems):
        raise ValueError("fixture must declare one or more supported stateful systems")
    if len(systems) > 1 and not isinstance(manifest.get("lifecycle_adapters"), dict):
        raise ValueError("multi-system fixtures require per-system lifecycle_adapters")
    if isinstance(manifest.get("lifecycle_adapters"), dict):
        if set(manifest["lifecycle_adapters"]) != set(systems):
            raise ValueError("lifecycle_adapters must exactly match declared stateful systems")

    dsns: dict[str, str] = {}
    prepared: dict[str, dict[str, Any]] = {}
    # All scripts, hashes, resource scopes and credentials are checked before connecting.
    for system in systems:
        env_name = SYSTEM_ENV[system]
        dsn = os.environ.get(env_name)
        if not dsn:
            raise ValueError(f"missing dedicated connection secret: {env_name}")
        dsns[system] = dsn
        prepared[system] = _prepare_system(manifest, system, repo_root)

    # All systems must be reachable before the first create/delete/produce operation.
    for system in systems:
        _preflight_system(system, dsns[system])

    ordered_systems = systems if phase == "setup" else list(reversed(systems))
    completed: list[str] = []
    for system in ordered_systems:
        try:
            count = _execute_system(system, dsns[system], prepared[system], phase)
        except Exception:
            raise RuntimeError(
                f"multi-system Fixture {phase} failed at {system}; completed systems={','.join(completed) or 'none'}; "
                "the namespace may be partially changed and requires explicit operator inspection"
            ) from None
        completed.append(system)
        print(f"FIXTURE_LIFECYCLE_SYSTEM_OK fixture_id={manifest['fixture_id']} phase={phase} system={system} operations={count}")
    print(f"FIXTURE_LIFECYCLE_OK fixture_id={manifest['fixture_id']} phase={phase} systems={len(systems)}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--phase", choices=("setup", "teardown"), required=True)
    parser.add_argument("--confirm-fixture-id", required=True)
    parser.add_argument("--expected-environment", required=True)
    parser.add_argument("--repo-root", default=str(ROOT))
    args = parser.parse_args()
    try:
        manifest = validator.load_manifest(args.manifest)
        return run_phase(manifest, args.phase, Path(args.repo_root).resolve(),
                         args.confirm_fixture_id, args.expected_environment)
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}; details suppressed to protect credentials", file=sys.stderr)
        return 2



if __name__ == "__main__":
    raise SystemExit(main())
