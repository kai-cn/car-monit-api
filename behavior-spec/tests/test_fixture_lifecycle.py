import hashlib
import importlib.util
import os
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
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect") as connect:
                with self.assertRaisesRegex(ValueError, "does not exactly match"):
                    lifecycle.run_phase(value, "setup", root, "another-fixture", "ci-isolated")
                connect.assert_not_called()

    def test_requires_protected_environment_approval_secret(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            env = self.env()
            env["BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE"] = "wrong-fixture"
            with patch.dict(os.environ, env, clear=True), patch.object(lifecycle, "connect") as connect:
                with self.assertRaisesRegex(ValueError, "approval secret"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()

    def test_rejects_multiple_stateful_systems(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            value["systems"] = ["gaussdb", "redis"]
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect") as connect:
                with self.assertRaisesRegex(ValueError, "exactly one database system"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()

    def test_executes_verified_setup_and_commits_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            connection = MagicMock()
            cursor = MagicMock()
            connection.cursor.return_value.__enter__.return_value = cursor
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect", return_value=connection) as connect, patch.object(lifecycle, "load_sql_statements", return_value=["CREATE TABLE synthetic_fixture (id INTEGER)", "INSERT INTO synthetic_fixture VALUES (1)"]):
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
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect", return_value=connection), patch.object(lifecycle, "load_sql_statements", return_value=["CREATE TABLE synthetic_fixture (id INTEGER)"]):
                with self.assertRaisesRegex(RuntimeError, "database lifecycle failed"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
            connection.rollback.assert_called_once()
            connection.close.assert_called_once()
            connection.commit.assert_not_called()

    def test_rejects_script_hash_change_before_connecting(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            value = self.fixture(root)
            (root / value["setup"]).write_text("DROP DATABASE production;", encoding="utf-8")
            with patch.dict(os.environ, self.env(), clear=True), patch.object(lifecycle, "connect") as connect:
                with self.assertRaisesRegex(ValueError, "setup_sha256 does not match"):
                    lifecycle.run_phase(value, "setup", root, value["fixture_id"], "ci-isolated")
                connect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
