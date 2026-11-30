import hashlib
import importlib.util
import os
import json
import sys
from types import SimpleNamespace
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("fixture_lifecycle", ROOT / "runner" / "fixture_lifecycle.py")
lifecycle = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(lifecycle)


class FixtureLifecycleTests(unittest.TestCase):
    def fixture(self, root):
        fixture_dir = root / "behavior-spec" / "fixtures"
        fixture_dir.mkdir(parents=True)
        setup = fixture_dir / "setup.sql"
        teardown = fixture_dir / "teardown.sql"
        setup.write_text("CREATE TABLE synthetic_fixture (id INTEGER); INSERT INTO synthetic_fixture VALUES (1);", encoding="utf-8")
        teardown.write_text("DROP TABLE synthetic_fixture;", encoding="utf-8")
        return {
            "schema_version": "1.0.0", "fixture_id": "synthetic-db-v1",
            "environment": "ci-isolated", "systems": ["gaussdb"],
            "namespace": "behavior_spec_synthetic_db", "setup": "behavior-spec/fixtures/setup.sql",
            "teardown": "behavior-spec/fixtures/teardown.sql",
            "setup_sha256": hashlib.sha256(setup.read_bytes()).hexdigest(),
            "teardown_sha256": hashlib.sha256(teardown.read_bytes()).hexdigest(),
            "replay_safe": True, "concurrency_safe": False,
            "contains_production_data": False, "owner": "tests"
        }

    def env(self):
        return {
            "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID": "ci-isolated",
            "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE": "synthetic-db-v1",
            "BEHAVIOR_SPEC_FIXTURE_GAUSSDB_DSN": "postgresql://synthetic.invalid/db"
        }

    def test_requires_exact_operator_fixture_confirmation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect_database") as connect:
                with self.assertRaisesRegex(ValueError, "does not exactly match"):
                    lifecycle.run_phase(value, "setup", root, "another-fixture", "ci-isolated")
                connect.assert_not_called()

    def test_requires_protected_environment_approval_secret(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            env = self.env()
            env["BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE"] = "wrong-fixture"
            with patch.dict(os.environ, env, clear=True), patch.object(lifecycle, "connect_database") as connect:
                with self.assertRaisesRegex(ValueError, "approval secret"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()

    def test_rejects_multiple_stateful_systems(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            value["systems"] = ["gaussdb", "redis"]
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect_database") as connect:
                with self.assertRaisesRegex(ValueError, "multi-system fixtures require lifecycle_adapters"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()

    def test_executes_verified_setup_and_commits_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            connection = MagicMock()
            cursor = MagicMock()
            connection.cursor.return_value.__enter__.return_value = cursor
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect_database", return_value=connection) as connect, patch.object(lifecycle, "load_sql_statements", return_value=["CREATE TABLE synthetic_fixture (id INTEGER)", "INSERT INTO synthetic_fixture VALUES (1)"]), patch.object(lifecycle, "_preflight_system"):
                result = lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            connect.assert_called_once_with("gaussdb", self.env()["BEHAVIOR_SPEC_FIXTURE_GAUSSDB_DSN"])
            self.assertEqual(cursor.execute.call_count, 2)
            connection.commit.assert_called_once()
            connection.close.assert_called_once()

    def test_rolls_back_and_closes_on_statement_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            connection = MagicMock()
            cursor = MagicMock()
            cursor.execute.side_effect = RuntimeError("synthetic failure")
            connection.cursor.return_value.__enter__.return_value = cursor
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect_database", return_value=connection), patch.object(lifecycle, "load_sql_statements", return_value=["CREATE TABLE synthetic_fixture (id INTEGER)"]), patch.object(lifecycle, "_preflight_system"):
                with self.assertRaisesRegex(RuntimeError, "multi-system Fixture setup failed"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            connection.rollback.assert_called_once()
            connection.close.assert_called_once()
            connection.commit.assert_not_called()

    def test_rejects_script_hash_change_before_connecting(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            (root / value["setup"]).write_text("DROP DATABASE production;", encoding="utf-8")
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect_database") as connect:
                with self.assertRaisesRegex(ValueError, "setup_sha256 does not match"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()


    def json_fixture(self, root, system, setup_plan, teardown_plan):
        fixture_dir = root / "behavior-spec" / "fixtures"
        fixture_dir.mkdir(parents=True, exist_ok=True)
        setup = fixture_dir / "setup.json"
        teardown = fixture_dir / "teardown.json"
        setup.write_text(json.dumps(setup_plan), encoding="utf-8")
        teardown.write_text(json.dumps(teardown_plan), encoding="utf-8")
        return {
            "schema_version": "1.0.0", "fixture_id": "synthetic-db-v1",
            "environment": "ci-isolated", "systems": [system],
            "namespace": "behavior_spec_synthetic_db", "setup": "behavior-spec/fixtures/setup.json",
            "teardown": "behavior-spec/fixtures/teardown.json",
            "setup_sha256": hashlib.sha256(setup.read_bytes()).hexdigest(),
            "teardown_sha256": hashlib.sha256(teardown.read_bytes()).hexdigest(),
            "replay_safe": True, "concurrency_safe": False,
            "contains_production_data": False, "owner": "tests"
        }

    def test_redis_lifecycle_is_namespace_scoped_and_setup_teardown_match(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            key = "behavior_spec:synthetic-db-v1:vehicle:1"
            setup = {"schema_version":"1.0.0","system":"redis","operations":[
                {"op":"set","key":key,"value":"synthetic-value","ttl_seconds":300}
            ]}
            teardown = {"schema_version":"1.0.0","system":"redis","operations":[
                {"op":"delete","key":key}
            ]}
            value = self.json_fixture(root, "redis", setup, teardown)
            client = MagicMock()
            redis_module = SimpleNamespace(Redis=SimpleNamespace(from_url=MagicMock(return_value=client)))
            env = {
                "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":value["fixture_id"],
                "BEHAVIOR_SPEC_FIXTURE_REDIS_URL":"redis://synthetic.invalid:6379/0"
            }
            with patch.dict(os.environ, env, clear=True), patch.dict(sys.modules, {"redis":redis_module}):
                result = lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            client.set.assert_called_once_with(key, "synthetic-value", ex=300)
            self.assertEqual(client.close.call_count, 2)

    def test_redis_teardown_must_match_exact_setup_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            setup = {"schema_version":"1.0.0","system":"redis","operations":[
                {"op":"set","key":"behavior_spec:synthetic-db-v1:a","value":"x","ttl_seconds":60}
            ]}
            teardown = {"schema_version":"1.0.0","system":"redis","operations":[
                {"op":"delete","key":"behavior_spec:synthetic-db-v1:b"}
            ]}
            value = self.json_fixture(root, "redis", setup, teardown)
            env = {
                "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":value["fixture_id"],
                "BEHAVIOR_SPEC_FIXTURE_REDIS_URL":"redis://synthetic.invalid:6379/0"
            }
            with patch.dict(os.environ, env, clear=True), patch.object(lifecycle, "_run_redis") as run:
                with self.assertRaisesRegex(ValueError, "must match exactly"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                run.assert_not_called()

    def test_elasticsearch_lifecycle_uses_exact_fixture_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            index = "behavior-spec-synthetic-db-v1"
            setup = {"schema_version":"1.0.0","system":"elasticsearch","operations":[
                {"op":"create_index","index":index},
                {"op":"index_document","index":index,"doc_id":"doc-1",
                 "document":{"fixture_id":"synthetic-db-v1","name":"synthetic"}}
            ]}
            teardown = {"schema_version":"1.0.0","system":"elasticsearch","operations":[
                {"op":"delete_index","index":index}
            ]}
            value = self.json_fixture(root, "elasticsearch", setup, teardown)
            client = MagicMock()
            client.ping.return_value = True
            es_module = SimpleNamespace(Elasticsearch=MagicMock(return_value=client))
            env = {
                "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":value["fixture_id"],
                "BEHAVIOR_SPEC_FIXTURE_ELASTICSEARCH_URL":"http://synthetic.invalid:9200"
            }
            with patch.dict(os.environ, env, clear=True), patch.dict(sys.modules, {"elasticsearch":es_module}):
                result = lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            client.indices.create.assert_called_once_with(index=index)
            client.index.assert_called_once_with(index=index,id="doc-1",
                body={"fixture_id":"synthetic-db-v1","name":"synthetic"},refresh=True)
            self.assertEqual(client.close.call_count, 2)


    def test_kafka_lifecycle_creates_topic_and_produces_only_synthetic_records(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            topic = "behavior-spec-synthetic-db-v1"
            setup = {"schema_version":"1.0.0","system":"kafka","operations":[
                {"op":"create_topic","topic":topic,"partitions":1,"replication_factor":1},
                {"op":"produce","topic":topic,"key":"behavior-spec:synthetic-db-v1:record-1",
                 "value":{"fixture_id":"synthetic-db-v1","status":"synthetic"}}
            ]}
            teardown = {"schema_version":"1.0.0","system":"kafka","operations":[
                {"op":"delete_topic","topic":topic}
            ]}
            value = self.json_fixture(root, "kafka", setup, teardown)
            future = MagicMock()
            admin = MagicMock()
            admin.create_topics.return_value = {topic: future}
            producer = MagicMock()
            producer.flush.return_value = 0
            kafka_module = SimpleNamespace(Producer=MagicMock(return_value=producer))
            admin_module = SimpleNamespace(
                AdminClient=MagicMock(return_value=admin),
                NewTopic=MagicMock(return_value="new-topic-spec")
            )
            env = {
                "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":value["fixture_id"],
                "BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS":"kafka.synthetic.invalid:9092"
            }
            with patch.dict(os.environ, env, clear=True), patch.dict(sys.modules, {
                "confluent_kafka":kafka_module, "confluent_kafka.admin":admin_module
            }):
                result = lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            admin.create_topics.assert_called_once()
            producer.produce.assert_called_once()
            producer.flush.assert_called_once_with(15)

    def test_kafka_setup_and_teardown_must_target_same_exact_topic(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            setup = {"schema_version":"1.0.0","system":"kafka","operations":[
                {"op":"create_topic","topic":"behavior-spec-synthetic-db-v1","partitions":1,"replication_factor":1},
                {"op":"produce","topic":"behavior-spec-synthetic-db-v1","key":"behavior-spec:synthetic-db-v1:one",
                 "value":{"fixture_id":"synthetic-db-v1"}}
            ]}
            teardown = {"schema_version":"1.0.0","system":"kafka","operations":[
                {"op":"delete_topic","topic":"behavior-spec-another-fixture"}
            ]}
            value = self.json_fixture(root, "kafka", setup, teardown)
            env = {
                "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":value["fixture_id"],
                "BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS":"kafka.synthetic.invalid:9092"
            }
            with patch.dict(os.environ, env, clear=True), patch.object(lifecycle, "_run_kafka") as run:
                with self.assertRaisesRegex(ValueError, "exact Fixture topic"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                run.assert_not_called()


    def multi_fixture(self, root):
        fixture_dir = root / "behavior-spec" / "fixtures"
        fixture_dir.mkdir(parents=True, exist_ok=True)
        plans = {
            "redis": (
                {"schema_version":"1.0.0","system":"redis","operations":[
                    {"op":"set","key":"behavior_spec:synthetic-db-v1:cache:1","value":"synthetic","ttl_seconds":120}
                ]},
                {"schema_version":"1.0.0","system":"redis","operations":[
                    {"op":"delete","key":"behavior_spec:synthetic-db-v1:cache:1"}
                ]}
            ),
            "kafka": (
                {"schema_version":"1.0.0","system":"kafka","operations":[
                    {"op":"create_topic","topic":"behavior-spec-synthetic-db-v1","partitions":1,"replication_factor":1},
                    {"op":"produce","topic":"behavior-spec-synthetic-db-v1","key":"behavior-spec:synthetic-db-v1:record",
                     "value":{"fixture_id":"synthetic-db-v1"}}
                ]},
                {"schema_version":"1.0.0","system":"kafka","operations":[
                    {"op":"delete_topic","topic":"behavior-spec-synthetic-db-v1"}
                ]}
            )
        }
        adapters = {}
        for system, (setup_plan, teardown_plan) in plans.items():
            setup = fixture_dir / f"{system}-setup.json"
            teardown = fixture_dir / f"{system}-teardown.json"
            setup.write_text(json.dumps(setup_plan), encoding="utf-8")
            teardown.write_text(json.dumps(teardown_plan), encoding="utf-8")
            adapters[system] = {
                "setup": f"behavior-spec/fixtures/{system}-setup.json",
                "teardown": f"behavior-spec/fixtures/{system}-teardown.json",
                "setup_sha256": hashlib.sha256(setup.read_bytes()).hexdigest(),
                "teardown_sha256": hashlib.sha256(teardown.read_bytes()).hexdigest()
            }
        return {
            "schema_version":"1.0.0", "fixture_id":"synthetic-db-v1",
            "environment":"ci-isolated", "systems":["redis","kafka"],
            "namespace":"behavior_spec_synthetic_db",
            "lifecycle_adapters":adapters,
            "replay_safe":True,"concurrency_safe":False,
            "contains_production_data":False,"owner":"tests"
        }

    def multi_env(self, fixture_id="synthetic-db-v1"):
        return {
            "BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID":"ci-isolated",
            "BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE":fixture_id,
            "BEHAVIOR_SPEC_FIXTURE_REDIS_URL":"redis://synthetic.invalid:6379/0",
            "BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS":"kafka.synthetic.invalid:9092"
        }

    def test_multi_system_setup_preflights_all_then_runs_declared_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.multi_fixture(root)
            events = []
            def preflight(system, dsn):
                events.append(("preflight", system))
            def execute(system, dsn, prepared, phase):
                events.append(("execute", system))
                return 1
            with patch.dict(os.environ, self.multi_env(), clear=True), \
                 patch.object(lifecycle, "_preflight_system", side_effect=preflight), \
                 patch.object(lifecycle, "_execute_system", side_effect=execute):
                result = lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            self.assertEqual(events, [
                ("preflight","redis"),("preflight","kafka"),
                ("execute","redis"),("execute","kafka")
            ])

    def test_multi_system_teardown_runs_in_reverse_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.multi_fixture(root)
            events = []
            with patch.dict(os.environ, self.multi_env(), clear=True), \
                 patch.object(lifecycle, "_preflight_system"), \
                 patch.object(lifecycle, "_execute_system", side_effect=lambda system, dsn, prepared, phase: events.append(system) or 1):
                result = lifecycle.run_phase(value, "teardown", root, value["fixture_id"], "ci-isolated")
            self.assertEqual(result, 0)
            self.assertEqual(events, ["kafka","redis"])

    def test_missing_later_system_secret_blocks_all_connections(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.multi_fixture(root)
            env = self.multi_env()
            env.pop("BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS")
            with patch.dict(os.environ, env, clear=True), \
                 patch.object(lifecycle, "_preflight_system") as preflight, \
                 patch.object(lifecycle, "_execute_system") as execute:
                with self.assertRaisesRegex(ValueError, "BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                preflight.assert_not_called()
                execute.assert_not_called()


if __name__ == "__main__":
    unittest.main()
