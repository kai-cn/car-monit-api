import importlib.util
import json
import tempfile
import unittest
import hashlib
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("validate_fixture", ROOT / "runner" / "validate_fixture.py")
validator = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(validator)


def manifest():
    return {"schema_version":"1.0.0","fixture_id":"synthetic-fixture-v1",
            "environment":"unit-test","systems":["http"],"namespace":"synthetic-fixture",
            "setup":None,"teardown":None,"replay_safe":True,"concurrency_safe":True,
            "contains_production_data":False,"owner":"tests"}


class FixtureValidationTests(unittest.TestCase):
    def test_metadata_only_synthetic_fixture_validates(self):
        self.assertEqual(validator.validate_manifest(manifest(), ROOT.parent), [])

    def test_production_data_is_rejected(self):
        value=manifest()
        value["contains_production_data"]=True
        self.assertTrue(any("must be false" in error for error in validator.validate_manifest(value, ROOT.parent)))

    def test_stateful_fixture_requires_setup_and_teardown(self):
        value=manifest()
        value["systems"]=["gaussdb"]
        self.assertTrue(any("require setup and teardown" in error for error in validator.validate_manifest(value, ROOT.parent)))

    def test_unknown_fields_are_rejected(self):
        value=manifest()
        value["database_password"]="secret"
        self.assertTrue(any("unsupported field" in error for error in validator.validate_manifest(value, ROOT.parent)))

    def test_script_hashes_are_verified_without_execution(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            fixture_dir=root/"behavior-spec"/"fixtures"
            fixture_dir.mkdir(parents=True)
            setup=fixture_dir/"setup.sql"
            teardown=fixture_dir/"teardown.sql"
            setup.write_text("-- setup fixture",encoding="utf-8")
            teardown.write_text("-- teardown fixture",encoding="utf-8")
            value=manifest()
            value.update(systems=["gaussdb"],setup="behavior-spec/fixtures/setup.sql",
                         teardown="behavior-spec/fixtures/teardown.sql",
                         setup_sha256=hashlib.sha256(setup.read_bytes()).hexdigest(),
                         teardown_sha256=hashlib.sha256(teardown.read_bytes()).hexdigest())
            self.assertEqual(validator.validate_manifest(value,root),[])
            value["setup_sha256"]="0"*64
            self.assertTrue(any("does not match" in error for error in validator.validate_manifest(value,root)))

    def test_path_traversal_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            value=manifest()
            value.update(setup="../outside.sql",teardown="../outside.sql",
                         setup_sha256="0"*64,teardown_sha256="0"*64)
            self.assertTrue(any("must resolve under" in error for error in validator.validate_manifest(value,Path(tmp))))


if __name__ == "__main__":
    unittest.main()
