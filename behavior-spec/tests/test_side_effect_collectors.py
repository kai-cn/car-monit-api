import importlib.util
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "runner" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


collector = load("collect_side_effects", "collect_side_effects.py")
combiner = load("combine_side_effect_snapshots", "combine_side_effect_snapshots.py")


class CollectorManifestTests(unittest.TestCase):
    def base(self):
        return {
            "schema_version": "1.0.0",
            "behavior_id": "API-SYNC-001",
            "fixture_id": "synthetic-sync-v1",
            "environment_id": "ci-isolated",
            "digest_key_env": "BEHAVIOR_SPEC_DIGEST_KEY",
            "max_records": 1000,
            "scopes": [
                {
                    "system": "gaussdb",
                    "scope": "vehicle-fixture",
                    "dsn_env": "BEHAVIOR_SPEC_GAUSSDB_DSN",
                    "table": "public.vehicle_fixture",
                    "namespace_column": "fixture_id",
                    "namespace_env": "BEHAVIOR_SPEC_FIXTURE_ID",
                    "columns": ["id", "status"],
                    "order_by": ["id"],
                },
                {
                    "system": "redis",
                    "scope": "redis-fixture",
                    "url_env": "BEHAVIOR_SPEC_REDIS_URL",
                    "key_prefix_env": "BEHAVIOR_SPEC_REDIS_PREFIX",
                },
                {
                    "system": "elasticsearch",
                    "scope": "es-fixture",
                    "url_env": "BEHAVIOR_SPEC_ES_URL",
                    "index": "snapshot_flow",
                    "namespace_field": "fixture_id",
                    "sort_field": "fixture_record_id",
                    "namespace_env": "BEHAVIOR_SPEC_FIXTURE_ID",
                },
                {
                    "system": "kafka",
                    "scope": "kafka-fixture",
                    "bootstrap_servers_env": "BEHAVIOR_SPEC_KAFKA_BOOTSTRAP",
                    "topic": "behavior-spec.synthetic",
                },
            ],
        }

    def test_manifest_accepts_explicit_isolated_system_scopes(self):
        self.assertEqual(collector.validate_manifest(self.base()), [])

    def test_checked_in_example_matches_manifest_validator(self):
        manifest = json.loads((ROOT / "fixtures" / "side-effect-collector.example.json").read_text(encoding="utf-8"))
        schema = json.loads((ROOT / "schemas" / "side-effect-collector.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        self.assertEqual(collector.validate_manifest(manifest), [])

    def test_manifest_rejects_arbitrary_sql_and_secret_literals(self):
        value = self.base()
        value["scopes"][0]["sql"] = "SELECT * FROM production"
        self.assertTrue(any("unsupported fields" in error for error in collector.validate_manifest(value)))

    def test_manifest_rejects_unsafe_identifiers(self):
        value = self.base()
        value["scopes"][0]["table"] = "vehicle; DROP TABLE users"
        self.assertTrue(any("table must be" in error for error in collector.validate_manifest(value)))

    def test_manifest_rejects_duplicate_scope(self):
        value = self.base()
        value["scopes"].append(dict(value["scopes"][0]))
        self.assertTrue(any("duplicates system/scope" in error for error in collector.validate_manifest(value)))

    def test_manifest_rejects_duplicate_projection_columns(self):
        value = self.base()
        value["scopes"][0]["columns"] = ["id", "id"]
        self.assertTrue(any("columns must not contain duplicates" in error for error in collector.validate_manifest(value)))

    def test_manifest_rejects_weak_digest_key(self):
        value = self.base()
        value["digest_key_env"] = "not-a-valid-env-name"
        self.assertTrue(any("digest_key_env" in error for error in collector.validate_manifest(value)))

    def test_sql_identifiers_are_quoted_by_dialect(self):
        self.assertEqual(collector.quote_identifier("vehicle_data", "postgresql"), '"vehicle_data"')
        self.assertEqual(collector.quote_identifier("vehicle_data", "mysql"), "`vehicle_data`")
        with self.assertRaisesRegex(ValueError, "unsafe SQL identifier"):
            collector.quote_identifier("vehicle;DROP", "postgresql")

    def test_keyed_digest_is_deterministic_and_does_not_expose_values(self):
        secret = "synthetic-plate-value"
        first = collector.keyed_digest(b"k" * 32, [{"plate": secret, "id": 1}])
        second = collector.keyed_digest(b"k" * 32, [{"id": 1, "plate": secret}])
        self.assertEqual(first, second)
        self.assertEqual(len(first), 64)
        self.assertNotIn(secret, first)


class SnapshotCombinerTests(unittest.TestCase):
    def phase(self, phase, row_count, digest):
        return {
            "schema_version": "1.0.0",
            "phase": phase,
            "behavior_id": "API-SYNC-001",
            "fixture_id": "synthetic-sync-v1",
            "environment_id": "ci-isolated",
            "side_effects": [
                {"system": "gaussdb", "scope": "vehicle-fixture",
                 "metrics": {"row_count": row_count, "digest": digest}}
            ],
        }

    def test_combine_computes_signed_delta_and_state_digests(self):
        before = self.phase("before", 3, "a" * 64)
        after = self.phase("after", 2, "b" * 64)
        result = combiner.combine(before, after)
        evidence = result["side_effects"][0]
        self.assertEqual(evidence["delta"]["row_count"], -1)
        self.assertEqual(evidence["delta"]["before_digest"], "a" * 64)
        self.assertEqual(evidence["delta"]["after_digest"], "b" * 64)

    def test_combine_rejects_different_fixture_or_environment(self):
        before = self.phase("before", 1, "a" * 64)
        after = self.phase("after", 1, "a" * 64)
        after["fixture_id"] = "other-fixture"
        with self.assertRaisesRegex(ValueError, "fixture_id mismatch"):
            combiner.combine(before, after)

    def test_combine_rejects_missing_scope(self):
        before = self.phase("before", 1, "a" * 64)
        after = self.phase("after", 1, "a" * 64)
        after["side_effects"] = []
        with self.assertRaisesRegex(ValueError, "scope sets differ"):
            combiner.combine(before, after)


if __name__ == "__main__":
    unittest.main()
