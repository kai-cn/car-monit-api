import importlib.util
import os
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "collect_side_effects_clients",
    ROOT / "runner" / "collect_side_effects.py",
)
collector = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collector)


class FakeDbCursor:
    def __init__(self):
        self.rows = [(1, "new"), (2, "done")]
        self.calls = []
        self.count = None
        self.closed = False

    def execute(self, sql, params=None):
        self.calls.append((sql, params))
        if sql.startswith("SELECT COUNT(*)"):
            self.count = 2

    def fetchone(self):
        return (self.count,)

    def fetchmany(self, size):
        rows, self.rows = self.rows[:size], self.rows[size:]
        return rows

    def close(self):
        self.closed = True


class FakeDbConnection:
    def __init__(self):
        self.db_cursor = FakeDbCursor()
        self.rolled_back = False
        self.closed = False

    def cursor(self):
        return self.db_cursor

    def rollback(self):
        self.rolled_back = True

    def close(self):
        self.closed = True


class ReadOnlyCollectorClientTests(unittest.TestCase):
    def setUp(self):
        self.env = {
            "BEHAVIOR_SPEC_TEST_DSN": "postgresql://fixture.invalid/db",
            "BEHAVIOR_SPEC_TEST_NAMESPACE": "synthetic-run-1",
            "BEHAVIOR_SPEC_TEST_URL": "redis://fixture.invalid/0",
            "BEHAVIOR_SPEC_TEST_PREFIX": "behavior_spec:synthetic-run-1:",
            "BEHAVIOR_SPEC_TEST_ES_URL": "http://fixture.invalid:9200",
            "BEHAVIOR_SPEC_TEST_KAFKA": "fixture.invalid:9092",
        }

    def test_database_collector_uses_read_only_parameterized_namespace(self):
        connection = FakeDbConnection()
        fake_driver = types.SimpleNamespace(
            connect=lambda dsn, connect_timeout: connection
        )
        scope = {
            "dsn_env": "BEHAVIOR_SPEC_TEST_DSN",
            "namespace_env": "BEHAVIOR_SPEC_TEST_NAMESPACE",
            "table": "public.vehicle_fixture",
            "namespace_column": "fixture_id",
            "columns": ["id", "status"],
            "order_by": ["id"],
        }
        with patch.dict(os.environ, self.env), patch.dict(sys.modules, {"psycopg": fake_driver}):
            result = collector.database_snapshot(scope, "gaussdb", b"k" * 32, 100)
        self.assertEqual(result["row_count"], 2)
        self.assertEqual(len(result["digest"]), 64)
        self.assertIn("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY",
                      connection.db_cursor.calls[0][0])
        select = connection.db_cursor.calls[2]
        self.assertIn('WHERE "fixture_id" = %s', select[0])
        self.assertEqual(select[1], ("synthetic-run-1",))
        self.assertTrue(connection.rolled_back)
        self.assertTrue(connection.closed)

    def test_redis_collector_hashes_only_dedicated_namespace_dump(self):
        class FakeRedis:
            def scan_iter(self, match, count):
                self.match = match
                return iter([b"behavior_spec:synthetic-run-1:a", b"behavior_spec:synthetic-run-1:a"])
            def dump(self, key):
                return b"serialized-synthetic-value"
            def close(self):
                self.closed = True
        client = FakeRedis()
        fake_module = types.SimpleNamespace(Redis=types.SimpleNamespace(
            from_url=lambda url, socket_timeout: client
        ))
        scope = {"url_env":"BEHAVIOR_SPEC_TEST_URL","key_prefix_env":"BEHAVIOR_SPEC_TEST_PREFIX"}
        with patch.dict(os.environ, self.env), patch.dict(sys.modules, {"redis": fake_module}):
            result = collector.redis_snapshot(scope, b"k" * 32, 100)
        self.assertEqual(result["key_count"], 1)
        self.assertEqual(result["bytes"], len(b"serialized-synthetic-value"))
        self.assertEqual(client.match, "behavior_spec:synthetic-run-1:*")
        self.assertTrue(client.closed)

    def test_elasticsearch_collector_uses_namespace_and_unique_sort_field(self):
        class FakeElasticsearch:
            def __init__(self, hosts, request_timeout):
                self.scroll_count = 0
                self.search_body = None
            def count(self, index, body):
                self.count_query = body
                return {"count": 2}
            def search(self, index, body, size, scroll, _source):
                self.search_body = body
                return {"_scroll_id":"scroll-1","hits":{"hits":[
                    {"sort":[1],"_id":"doc-1","_source":{"state":"new"}}
                ]}}
            def scroll(self, scroll_id, scroll):
                self.last_scroll_request = scroll_id
                self.scroll_count += 1
                if self.scroll_count == 1:
                    return {"_scroll_id":"scroll-2","hits":{"hits":[
                        {"sort":[2],"_id":"doc-2","_source":{"state":"done"}}
                    ]}}
                return {"_scroll_id":"scroll-3","hits":{"hits":[]}}
            def clear_scroll(self, scroll_id):
                self.cleared_scroll_id = scroll_id
            def close(self):
                self.closed = True
        client_holder = {}
        def create_client(*args, **kwargs):
            client_holder["client"] = FakeElasticsearch(*args, **kwargs)
            return client_holder["client"]
        fake_module = types.SimpleNamespace(Elasticsearch=create_client)
        scope = {"url_env":"BEHAVIOR_SPEC_TEST_ES_URL","index":"snapshot_flow",
                 "namespace_field":"fixture_id","namespace_env":"BEHAVIOR_SPEC_TEST_NAMESPACE",
                 "sort_field":"fixture_record_id"}
        with patch.dict(os.environ, self.env), patch.dict(sys.modules, {"elasticsearch": fake_module}):
            result = collector.elasticsearch_snapshot(scope, b"k" * 32, 100)
        client = client_holder["client"]
        self.assertEqual(result["document_count"], 2)
        self.assertEqual(client.search_body["sort"], [{"fixture_record_id":"asc"}])
        self.assertEqual(client.last_scroll_request, "scroll-2")
        self.assertEqual(client.cleared_scroll_id, "scroll-3")
        self.assertTrue(client.closed)

    def test_kafka_collector_reads_watermarks_without_consuming_messages(self):
        class FakeTopicPartition:
            def __init__(self, topic, partition):
                self.topic = topic
                self.partition = partition
        class FakeConsumer:
            def __init__(self, config):
                self.config = config
                self.watermark_calls = 0
                self.closed = False
            def list_topics(self, topic, timeout):
                metadata = types.SimpleNamespace(error=None, partitions={0:None,1:None})
                return types.SimpleNamespace(topics={topic:metadata})
            def get_watermark_offsets(self, partition, timeout, cached):
                self.watermark_calls += 1
                return (0, 3) if partition.partition == 0 else (1, 4)
            def close(self):
                self.closed = True
        holder = {}
        def create_consumer(config):
            holder["consumer"] = FakeConsumer(config)
            return holder["consumer"]
        fake_module = types.SimpleNamespace(Consumer=create_consumer, TopicPartition=FakeTopicPartition)
        scope = {"scope":"kafka:fixture-topic","bootstrap_servers_env":"BEHAVIOR_SPEC_TEST_KAFKA","topic":"behavior-spec.synthetic"}
        with patch.dict(os.environ, self.env), patch.dict(sys.modules, {"confluent_kafka": fake_module}):
            result = collector.kafka_snapshot(scope, b"k" * 32, 100)
        consumer = holder["consumer"]
        self.assertEqual(result["partition_count"], 2)
        self.assertEqual(result["message_count"], 6)
        self.assertEqual(result["offset"], 7)
        self.assertEqual(consumer.watermark_calls, 4)
        self.assertFalse(consumer.config["enable.auto.commit"])
        self.assertTrue(consumer.closed)


if __name__ == "__main__":
    unittest.main()
