import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
SPEC = importlib.util.spec_from_file_location(
    "audit_runtime_build_identity_implementations",
    RUNNER / "audit_runtime_build_identity_implementations.py",
)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


class RuntimeBuildIdentityImplementationAuditTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        for path in ("java/Build.java", "python/build.py", "go/build.go", "rust/lib.rs", "cpp/main.cpp"):
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("ROUTE_MARKER CACHE_CONTROL_NO_STORE\n", encoding="utf-8")
        self.manifest = {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.runtime-build-identity-implementation-matrix",
            "source_repository":"kai-cn/car-monit-backend",
            "implementations":[
                {"variant":"java","status":"IMPLEMENTED","source_files":["java/Build.java"],
                 "required_markers":["java/Build.java|ROUTE_MARKER","java/Build.java|CACHE_CONTROL_NO_STORE"]},
                {"variant":"python","status":"IMPLEMENTED","source_files":["python/build.py"],
                 "required_markers":["python/build.py|ROUTE_MARKER"]},
                {"variant":"go","status":"IMPLEMENTED","source_files":["go/build.go"],
                 "required_markers":["go/build.go|ROUTE_MARKER"]},
                {"variant":"rust","status":"PENDING_IMPLEMENTATION","source_files":["rust/lib.rs"],"required_markers":[]},
                {"variant":"cpp","status":"PENDING_IMPLEMENTATION","source_files":["cpp/main.cpp"],"required_markers":[]},
                {"variant":"kotlin","status":"SOURCE_NOT_PRESENT","source_files":[],"required_markers":[]},
                {"variant":"csharp","status":"SOURCE_NOT_PRESENT","source_files":[],"required_markers":[]}
            ]
        }

    def tearDown(self):
        self.temp.cleanup()

    def test_audits_implemented_pending_and_source_absent_variants(self):
        report=audit.audit_implementation_matrix(self.manifest,self.root,"a"*40)
        self.assertEqual(report["status"],"VALID")
        self.assertEqual(report["summary"],{
            "variants_total":7,"implemented":3,
            "pending_implementation":2,"source_not_present":2
        })

    def test_implemented_variant_requires_every_declared_marker(self):
        manifest=dict(self.manifest)
        entries=[dict(item) for item in self.manifest["implementations"]]
        entries[0]["required_markers"]=["java/Build.java|MISSING_MARKER"]
        manifest["implementations"]=entries
        report=audit.audit_implementation_matrix(manifest,self.root,"a"*40)
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("required implementation marker is missing" in item for item in report["errors"]))

    def test_rejects_path_traversal_and_missing_source_files(self):
        manifest=dict(self.manifest)
        entries=[dict(item) for item in self.manifest["implementations"]]
        entries[0]["source_files"]=["../../outside.java"]
        manifest["implementations"]=entries
        report=audit.audit_implementation_matrix(manifest,self.root,"a"*40)
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("unsafe source path" in item for item in report["errors"]))

    def test_requires_exact_seven_language_inventory(self):
        manifest=dict(self.manifest)
        manifest["implementations"]=self.manifest["implementations"][:-1]
        report=audit.audit_implementation_matrix(manifest,self.root,"a"*40)
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("exactly the seven supported variants" in item for item in report["errors"]))


if __name__ == "__main__":
    unittest.main()
