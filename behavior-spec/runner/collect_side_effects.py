#!/usr/bin/env python3
"""采集隔离 Fixture 的脱敏数据源快照；只读访问，不执行 Fixture 或业务写操作。"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
import sys
import urllib.parse
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from typing import Any
from uuid import UUID

SYSTEMS = {"gaussdb", "postgresql", "mysql", "redis", "elasticsearch", "kafka"}
ENV_NAME = re.compile(r"^[A-Z][A-Z0-9_]*$")
IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
COUNTERS = {
    "count", "row_count", "key_count", "document_count", "message_count",
    "bytes", "offset", "partition_count", "success_count", "failure_count",
    "stream_length", "index_count",
}


def load_manifest(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read collector manifest: {exc}") from exc


def validate_manifest(manifest: Any) -> list[str]:
    """只接受显式作用域和环境变量引用，拒绝任意 SQL、URL 与凭据字段。"""
    errors: list[str] = []
    if not isinstance(manifest, dict):
        return ["manifest must be a JSON object"]
    allowed = {"schema_version", "behavior_id", "fixture_id", "environment_id",
               "digest_key_env", "max_records", "scopes"}
    extra = set(manifest) - allowed
    if extra:
        errors.append("unsupported manifest fields: " + ", ".join(sorted(extra)))
    if manifest.get("schema_version") != "1.0.0":
        errors.append("schema_version must be 1.0.0")
    if not isinstance(manifest.get("behavior_id"), str) or not re.fullmatch(r"[A-Z][A-Z0-9-]+", manifest["behavior_id"]):
        errors.append("behavior_id is invalid")
    for field in ("fixture_id", "environment_id"):
        if not isinstance(manifest.get(field), str) or not manifest[field].strip():
            errors.append(f"{field} must be a non-empty string")
    key_env = manifest.get("digest_key_env")
    if not isinstance(key_env, str) or not ENV_NAME.fullmatch(key_env):
        errors.append("digest_key_env must be an environment variable name")
    limit = manifest.get("max_records", 10000)
    if not isinstance(limit, int) or isinstance(limit, bool) or not 1 <= limit <= 100000:
        errors.append("max_records must be between 1 and 100000")
    scopes = manifest.get("scopes")
    if not isinstance(scopes, list) or not scopes:
        errors.append("scopes must be a non-empty array")
        return errors
    seen: set[tuple[str, str]] = set()
    for index, scope in enumerate(scopes):
        prefix = f"scopes[{index}]"
        if not isinstance(scope, dict):
            errors.append(f"{prefix} must be an object")
            continue
        system, name = scope.get("system"), scope.get("scope")
        if system not in SYSTEMS:
            errors.append(f"{prefix}.system is unsupported")
            continue
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}", name):
            errors.append(f"{prefix}.scope must be a stable non-secret label")
        elif (system, name) in seen:
            errors.append(f"{prefix} duplicates system/scope")
        else:
            seen.add((system, name))
        common = {"system", "scope"}
        if system in {"gaussdb", "postgresql", "mysql"}:
            required = {"dsn_env", "table", "namespace_column", "namespace_env", "columns", "order_by"}
            allowed_scope = common | required
            for field in required - set(scope):
                errors.append(f"{prefix}.{field} is required")
            for field in ("dsn_env", "namespace_env"):
                if field in scope and (not isinstance(scope[field], str) or not ENV_NAME.fullmatch(scope[field])):
                    errors.append(f"{prefix}.{field} must be an environment variable name")
            table = scope.get("table")
            if isinstance(table, str):
                parts = table.split(".")
                if len(parts) not in {1, 2} or any(not IDENTIFIER.fullmatch(part) for part in parts):
                    errors.append(f"{prefix}.table must be table or schema.table with simple identifiers")
            for field in ("namespace_column",):
                if field in scope and (not isinstance(scope[field], str) or not IDENTIFIER.fullmatch(scope[field])):
                    errors.append(f"{prefix}.{field} must be a simple identifier")
            columns = scope.get("columns")
            if not isinstance(columns, list) or not columns or any(not isinstance(x, str) or not IDENTIFIER.fullmatch(x) for x in columns):
                errors.append(f"{prefix}.columns must contain simple identifiers")
            if isinstance(columns, list) and all(isinstance(x, str) for x in columns) and len(set(columns)) != len(columns):
                errors.append(f"{prefix}.columns must not contain duplicates")
            order_by = scope.get("order_by")
            if not isinstance(order_by, list) or not order_by or any(not isinstance(x, str) or x not in (columns or []) for x in order_by):
                errors.append(f"{prefix}.order_by must be a non-empty subset of columns")
            elif len(set(order_by)) != len(order_by):
                errors.append(f"{prefix}.order_by must not contain duplicates")
        elif system == "redis":
            allowed_scope = common | {"url_env", "key_prefix_env"}
            for field in ("url_env", "key_prefix_env"):
                if not isinstance(scope.get(field), str) or not ENV_NAME.fullmatch(scope[field]):
                    errors.append(f"{prefix}.{field} must be an environment variable name")
        elif system == "elasticsearch":
            allowed_scope = common | {"url_env", "index", "namespace_field", "namespace_env", "sort_field"}
            for field in ("url_env", "namespace_env"):
                if not isinstance(scope.get(field), str) or not ENV_NAME.fullmatch(scope[field]):
                    errors.append(f"{prefix}.{field} must be an environment variable name")
            if not isinstance(scope.get("index"), str) or not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", scope["index"]):
                errors.append(f"{prefix}.index must be a lowercase Elasticsearch index name")
            for field in ("namespace_field", "sort_field"):
                if not isinstance(scope.get(field), str) or not IDENTIFIER.fullmatch(scope[field]):
                    errors.append(f"{prefix}.{field} must be a simple identifier")
        else:
            allowed_scope = common | {"bootstrap_servers_env", "topic"}
            if not isinstance(scope.get("bootstrap_servers_env"), str) or not ENV_NAME.fullmatch(scope["bootstrap_servers_env"]):
                errors.append(f"{prefix}.bootstrap_servers_env must be an environment variable name")
            if not isinstance(scope.get("topic"), str) or not scope["topic"].strip():
                errors.append(f"{prefix}.topic is required")
        extra_scope = set(scope) - allowed_scope
        if extra_scope:
            errors.append(f"{prefix} has unsupported fields: " + ", ".join(sorted(extra_scope)))
    return errors


def required_env(name: str) -> str:
    if not ENV_NAME.fullmatch(name):
        raise ValueError("invalid environment variable reference")
    value = os.environ.get(name)
    if not value:
        raise ValueError(f"required environment variable is not set: {name}")
    return value


def canonical(value: Any) -> Any:
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    if isinstance(value, Decimal):
        return {"$decimal": str(value)}
    if isinstance(value, UUID):
        return str(value)
    if isinstance(value, bytes):
        return {"$bytes_sha256": hashlib.sha256(value).hexdigest(), "$bytes_length": len(value)}
    if isinstance(value, dict):
        return {str(k): canonical(v) for k, v in sorted(value.items(), key=lambda item: str(item[0]))}
    if isinstance(value, (list, tuple)):
        return [canonical(item) for item in value]
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    return str(value)


class DigestAccumulator:
    """以 HMAC 流式汇总记录，避免将原始业务数据写入证据文件。"""
    def __init__(self, key: bytes, max_bytes: int = 64 * 1024 * 1024):
        self._digest = hmac.new(key, digestmod=hashlib.sha256)
        self._max_bytes = max_bytes
        self.bytes = 0

    def add(self, record: Any) -> None:
        encoded = json.dumps(canonical(record), ensure_ascii=False, sort_keys=True,
                             separators=(",", ":"), allow_nan=False).encode("utf-8")
        self.bytes += len(encoded) + 1
        if self.bytes > self._max_bytes:
            raise ValueError("snapshot exceeds the 64 MiB digest safety limit")
        self._digest.update(encoded)
        self._digest.update(b"\n")

    def hexdigest(self) -> str:
        return self._digest.hexdigest()


def keyed_digest(key: bytes, records: list[Any]) -> str:
    accumulator = DigestAccumulator(key)
    for record in records:
        accumulator.add(record)
    return accumulator.hexdigest()


def quote_identifier(identifier: str, dialect: str) -> str:
    if not IDENTIFIER.fullmatch(identifier):
        raise ValueError("unsafe SQL identifier")
    quote = "`" if dialect == "mysql" else '"'
    return quote + identifier + quote


def database_snapshot(scope: dict[str, Any], system: str, digest_key: bytes,
                      max_records: int) -> dict[str, Any]:
    """在只读可重复读事务中，仅采集 Fixture 命名空间内的显式列投影。"""
    dsn = required_env(scope["dsn_env"])
    namespace = required_env(scope["namespace_env"])
    dialect = "mysql" if system == "mysql" else "postgresql"
    if system == "mysql":
        try:
            import pymysql
        except ImportError:
            raise RuntimeError("MySQL collector requires the optional PyMySQL adapter dependency") from None
        parsed = urllib.parse.urlparse(dsn)
        if parsed.scheme not in {"mysql", "mysql+pymysql"} or not parsed.hostname or not parsed.path.strip("/"):
            raise ValueError("MySQL DSN must use mysql://user:password@host:port/database")
        connection = pymysql.connect(host=parsed.hostname, port=parsed.port or 3306,
            user=urllib.parse.unquote(parsed.username or ""), password=urllib.parse.unquote(parsed.password or ""),
            database=urllib.parse.unquote(parsed.path.lstrip("/")), connect_timeout=5, read_timeout=15,
            write_timeout=5, autocommit=False)
    else:
        try:
            import psycopg
        except ImportError:
            raise RuntimeError("GaussDB/PostgreSQL collector requires psycopg 3") from None
        connection = psycopg.connect(dsn, connect_timeout=5)
    try:
        cursor = connection.cursor()
        try:
            cursor.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
            table_parts = scope["table"].split(".")
            table = ".".join(quote_identifier(part, dialect) for part in table_parts)
            namespace_column = quote_identifier(scope["namespace_column"], dialect)
            columns = ", ".join(quote_identifier(item, dialect) for item in scope["columns"])
            order = ", ".join(quote_identifier(item, dialect) for item in scope["order_by"])
            predicate = f"{namespace_column} = %s"
            cursor.execute(f"SELECT COUNT(*) FROM {table} WHERE {predicate}", (namespace,))
            count = int(cursor.fetchone()[0])
            if count > max_records:
                raise ValueError(f"{system} scope exceeds max_records; narrow the synthetic namespace")
            cursor.execute(f"SELECT {columns} FROM {table} WHERE {predicate} ORDER BY {order}", (namespace,))
            accumulator = DigestAccumulator(digest_key)
            order_indexes = [scope["columns"].index(name) for name in scope["order_by"]]
            seen_order_keys: set[str] = set()
            read_count = 0
            while True:
                rows = cursor.fetchmany(500)
                if not rows:
                    break
                read_count += len(rows)
                if read_count > max_records:
                    raise ValueError(f"{system} scope exceeded max_records while reading")
                for row in rows:
                    order_key = json.dumps(canonical([row[index] for index in order_indexes]),
                                           ensure_ascii=False, sort_keys=True, separators=(",", ":"))
                    if order_key in seen_order_keys:
                        raise ValueError(f"{system} order_by columns are not unique within the fixture scope")
                    seen_order_keys.add(order_key)
                    accumulator.add(list(row))
            if read_count != count:
                raise RuntimeError(f"{system} row count changed during read-only snapshot")
            return {"row_count": count, "digest": accumulator.hexdigest()}
        finally:
            cursor.close()
    except ValueError:
        raise
    except Exception as exc:
        raise RuntimeError(f"{system} snapshot collection failed ({type(exc).__name__})") from None
    finally:
        try:
            connection.rollback()
        finally:
            connection.close()


def redis_snapshot(scope: dict[str, Any], digest_key: bytes, max_records: int) -> dict[str, Any]:
    """只读取专属前缀下的序列化摘要，不输出 Redis key 或 value。"""
    try:
        import redis
    except ImportError:
        raise RuntimeError("Redis collector requires redis-py") from None
    client = redis.Redis.from_url(required_env(scope["url_env"]), socket_timeout=5)
    prefix = required_env(scope["key_prefix_env"])
    if not prefix.startswith("behavior_spec:") or "*" in prefix or "?" in prefix:
        raise ValueError("Redis key prefix must be a dedicated behavior_spec: namespace")
    records = []
    seen_keys = set()
    total_bytes = 0
    try:
        for key in client.scan_iter(match=prefix + "*", count=500):
            if key in seen_keys:
                continue
            seen_keys.add(key)
            if len(records) >= max_records:
                raise ValueError("Redis scope exceeds max_records; narrow the synthetic namespace")
            dumped = client.dump(key)
            if dumped is None:
                raise RuntimeError("Redis key expired during snapshot; retry with a stable fixture")
            total_bytes += len(dumped)
            if total_bytes > 16 * 1024 * 1024:
                raise ValueError("Redis snapshot exceeds the 16 MiB safety limit")
            records.append([key, dumped])
        records.sort(key=lambda item: item[0])
        return {"key_count": len(records), "bytes": total_bytes,
                "keys_digest": keyed_digest(digest_key, [row[0] for row in records]),
                "digest": keyed_digest(digest_key, records)}
    finally:
        client.close()


def elasticsearch_snapshot(scope: dict[str, Any], digest_key: bytes,
                           max_records: int) -> dict[str, Any]:
    """按 Fixture 命名空间和稳定排序字段读取 ES 文档并计算 HMAC。"""
    try:
        from elasticsearch import Elasticsearch
    except ImportError:
        raise RuntimeError("Elasticsearch collector requires elasticsearch-py 7.x") from None
    client = Elasticsearch([required_env(scope["url_env"])], request_timeout=10)
    index = scope["index"]
    namespace = required_env(scope["namespace_env"])
    query = {"term": {scope["namespace_field"]: namespace}}
    scroll_id = None
    try:
        count = int(client.count(index=index, body={"query": query})["count"])
        if count > max_records:
            raise ValueError("Elasticsearch scope exceeds max_records; narrow the synthetic namespace")
        response = client.search(index=index, body={"query": query,
            "sort": [{scope["sort_field"]: "asc"}]}, size=min(500, max_records),
            scroll="1m", _source=True)
        scroll_id = response.get("_scroll_id")
        accumulator = DigestAccumulator(digest_key)
        seen_sort_values: set[str] = set()
        read_count = 0
        while True:
            hits = response.get("hits", {}).get("hits", [])
            if not hits:
                break
            for hit in hits:
                read_count += 1
                if read_count > max_records:
                    raise ValueError("Elasticsearch scroll exceeded max_records")
                sort_values = hit.get("sort")
                if not isinstance(sort_values, list) or len(sort_values) != 1:
                    raise RuntimeError("Elasticsearch did not return the configured stable sort value")
                sort_key = json.dumps(canonical(sort_values[0]), ensure_ascii=False, sort_keys=True)
                if sort_key in seen_sort_values:
                    raise ValueError("Elasticsearch sort_field is not unique within the fixture namespace")
                seen_sort_values.add(sort_key)
                accumulator.add([sort_values[0], hit.get("_id"), hit.get("_source")])
            response = client.scroll(scroll_id=scroll_id, scroll="1m")
            scroll_id = response.get("_scroll_id", scroll_id)
        if read_count != count:
            raise RuntimeError("Elasticsearch document count changed during snapshot")
        return {"document_count": count, "digest": accumulator.hexdigest()}
    except ValueError:
        raise
    except Exception as exc:
        raise RuntimeError(f"Elasticsearch snapshot collection failed ({type(exc).__name__})") from None
    finally:
        if scroll_id:
            try:
                client.clear_scroll(scroll_id=scroll_id)
            except Exception:
                pass
        client.close()


def kafka_snapshot(scope: dict[str, Any], digest_key: bytes, max_records: int) -> dict[str, Any]:
    """只读取 topic partition watermarks，不消费消息或提交消费位点。"""
    try:
        from confluent_kafka import Consumer, TopicPartition
    except ImportError:
        raise RuntimeError("Kafka collector requires confluent-kafka") from None
    consumer = Consumer({
        "bootstrap.servers": required_env(scope["bootstrap_servers_env"]),
        "group.id": "behavior-spec-snapshot-" + re.sub(r"[^A-Za-z0-9_-]", "-", scope["scope"])[:80],
        "enable.auto.commit": False,
        "enable.auto.offset.store": False,
        "enable.partition.eof": True,
    })
    try:
        metadata = consumer.list_topics(scope["topic"], timeout=10)
        topic = metadata.topics.get(scope["topic"])
        if topic is None or topic.error is not None:
            raise RuntimeError("Kafka topic metadata is unavailable")
        records = []
        total_messages = 0
        total_offset = 0
        partition_ids = sorted(topic.partitions)
        if len(partition_ids) > max_records:
            raise ValueError("Kafka topic exceeds max_records partition limit")
        for partition_id in partition_ids:
            low, high = consumer.get_watermark_offsets(
                TopicPartition(scope["topic"], partition_id), timeout=10, cached=False
            )
            total_messages += high - low
            total_offset += high
            records.append([partition_id, low, high])
        verification = []
        for partition_id in partition_ids:
            low, high = consumer.get_watermark_offsets(
                TopicPartition(scope["topic"], partition_id), timeout=10, cached=False
            )
            verification.append([partition_id, low, high])
        if records != verification:
            raise RuntimeError("Kafka topic changed during watermark snapshot; retry when the fixture topic is quiescent")
        return {"partition_count": len(records), "message_count": total_messages,
                "offset": total_offset, "digest": keyed_digest(digest_key, records)}
    except Exception as exc:
        raise RuntimeError(f"Kafka snapshot collection failed ({type(exc).__name__})") from None
    finally:
        consumer.close()


def environment_references(manifest: dict[str, Any]) -> set[str]:
    """列出本次采集必需的环境变量名；只用于预检，不读取或返回变量值。"""
    references = {manifest["digest_key_env"]}
    for scope in manifest["scopes"]:
        for field in ("dsn_env", "namespace_env", "url_env", "key_prefix_env", "bootstrap_servers_env"):
            value = scope.get(field)
            if value is not None:
                references.add(value)
    return references


def collect(manifest: dict[str, Any], phase: str) -> dict[str, Any]:
    errors = validate_manifest(manifest)
    if errors:
        raise ValueError("; ".join(errors))
    if phase not in {"before", "after"}:
        raise ValueError("phase must be before or after")
    digest_key = required_env(manifest["digest_key_env"]).encode("utf-8")
    if len(digest_key) < 32:
        raise ValueError("digest key must contain at least 32 UTF-8 bytes")
    max_records = manifest.get("max_records", 10000)
    items = []
    for scope in manifest["scopes"]:
        system = scope["system"]
        if system in {"gaussdb", "postgresql", "mysql"}:
            metrics = database_snapshot(scope, system, digest_key, max_records)
        elif system == "redis":
            metrics = redis_snapshot(scope, digest_key, max_records)
        elif system == "elasticsearch":
            metrics = elasticsearch_snapshot(scope, digest_key, max_records)
        else:
            metrics = kafka_snapshot(scope, digest_key, max_records)
        items.append({"system": system, "scope": scope["scope"], "metrics": metrics})
    return {
        "schema_version": "1.0.0",
        "phase": phase,
        "behavior_id": manifest["behavior_id"],
        "fixture_id": manifest["fixture_id"],
        "environment_id": manifest["environment_id"],
        "side_effects": items,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--phase", choices=("before", "after"))
    parser.add_argument("--out")
    parser.add_argument("--validate-only", action="store_true")
    args = parser.parse_args()
    try:
        manifest = load_manifest(args.manifest)
        errors = validate_manifest(manifest)
        if errors:
            raise ValueError("; ".join(errors))
        if args.validate_only:
            print(f"COLLECTOR_MANIFEST_OK scopes={len(manifest['scopes'])}")
            return 0
        if not args.phase or not args.out:
            raise ValueError("--phase and --out are required unless --validate-only is used")
        result = collect(manifest, args.phase)
        output = Path(args.out)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"SIDE_EFFECT_SNAPSHOT_OK phase={args.phase} scopes={len(result['side_effects'])}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError, RuntimeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:
        # 第三方客户端异常可能包含连接细节；仅记录异常类型，避免把凭据写入 CI 日志。
        print(f"ERROR: side-effect collection failed ({type(exc).__name__})", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
