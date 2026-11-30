import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
sys.path.insert(0, str(RUNNER))
SPEC = importlib.util.spec_from_file_location(
    "register_live_evidence", RUNNER / "register_live_evidence.py"
)
register = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(register)
import live_evidence


class RegisterLiveEvidenceTests(unittest.TestCase):
    def write_json(self, path: Path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    def endpoint(self, behavior_id="HTTP-001", preview=False):
        digest = "a" * 64
        return {
            "behavior_id": behavior_id,
            "method": "GET",
            "endpoint": "/v1/ping",
            "request_sha256": "b" * 64,
            "status": 200,
            "sha256_full": digest,
            "error": None,
            "stable": True,
            "body_preview_captured": preview,
            "stability_samples": [
                {"status": 200, "sha256_full": digest, "error": None},
                {"status": 200, "sha256_full": digest, "error": None},
                {"status": 200, "sha256_full": digest, "error": None}
            ]
        }

    def build_inputs(self, root: Path, mismatch=False, preview=False):
        artifact_dir = root / "probes"
        results = []
        for variant in ("java", "python"):
            endpoint = self.endpoint("HTTP-001" if not mismatch or variant == "java" else "HTTP-002", preview)
            build_ref = "a"*40 if variant == "java" else "b"*40
            build_ref = "a" * 40 if variant == "java" else "b" * 40
            identity_payload = {
                "schema_version":"1.0.0",
                "environment_id":"behavior-spec-isolated",
                "variant":variant,
                "build_ref":build_ref
            }
            identity = {
                **identity_payload,
                "status":"VERIFIED",
                "identity_sha256":live_evidence.canonical_sha256(identity_payload)
            }
            artifact = {
                "schema_version": "1.0.0",
                "variant": variant,
                "build_ref": build_ref,
                "environment_id": "behavior-spec-isolated",
                "build_identity": {
                    "schema_version":"1.0.0","verified":True,
                    "path":"/.well-known/behavior-spec-build","http_status":200,
                    "variant":variant,"build_ref":build_ref,
                    "environment_id":"behavior-spec-isolated","identity_sha256":"a"*64
                },
                "mode": "full",
                "endpoint_count": 1,
                "error": None,
                "deployment_identity": identity,
                "endpoints": [endpoint]
            }
            self.write_json(artifact_dir / f"{variant}.json", artifact)
            results.append({
                "variant": variant,
                "artifact": f"artifacts/behavior-spec/probes/{variant}.json",
                "scenario_count": 1
            })
        comparison = {
            "variant_count": 2, "pair_count": 2, "blocking_count": 0,
            "pairs": [
                {"baseline":"java","candidate":"python","scenario_count":1,"blocking_count":0},
                {"baseline":"python","candidate":"java","scenario_count":1,"blocking_count":0}
            ]
        }
        matrix_run = {
            "schema_version": "1.0.0",
            "probe_complete": True,
            "probe_summary": {
                "complete": True, "failures": [], "scenario_count": 1,
                "target_count": 2, "results": results
            },
            "comparison": comparison
        }
        matrix_run_path = root / "matrix-run.json"
        matrix_report_path = root / "matrix-report.json"
        self.write_json(matrix_run_path, matrix_run)
        self.write_json(matrix_report_path, comparison)
        self.write_json(artifact_dir / "matrix-summary.json", matrix_run["probe_summary"])
        return matrix_run, artifact_dir, matrix_run_path, matrix_report_path

    def build(self, root: Path, **kwargs):
        matrix_run, artifact_dir, matrix_run_path, matrix_report_path = self.build_inputs(root, **kwargs)
        import hashlib
        target_matrix = {"schema_version":"1.0.0","targets":[{"variant":"java"},{"variant":"python"}]}
        target_matrix_path = root / "target-matrix.json"
        self.write_json(target_matrix_path, target_matrix)
        target_matrix_digest = register.canonical_sha256(target_matrix)
        preflight = {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.isolated-environment-preflight",
            "status":"READY",
            "source_revision":"c" * 40,
            "workflow":{"repository":"kai-cn/car-monit-api","ref":"refs/heads/master","run_id":555,"run_attempt":1},
            "catalog_sha256":"e" * 64,
            "target_matrix_sha256":target_matrix_digest,
            "environment_id_sha256":hashlib.sha256(b"behavior-spec-isolated").hexdigest(),
            "summary":{"enabled_targets":2,"enabled_scenarios":1,"blockers":0},
            "targets":[{"variant":"java"},{"variant":"python"}],
            "errors":[]
        }
        preflight_path = root / "isolated-preflight-report.json"
        self.write_json(preflight_path, preflight)
        return register.build_manifest(
            matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
            "kai-cn/car-monit-api", "refs/heads/master", 555, 1,
            matrix_run_path, matrix_report_path, "e" * 64,
            {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}},
            preflight_report=preflight, preflight_report_path=preflight_path,
            target_matrix_sha256=target_matrix_digest,target_matrix_path=target_matrix_path
        )

    def test_registers_only_complete_matrix_as_pending_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = self.build(root)
            self.assertEqual(manifest["status"], "PENDING_REVIEW")
            self.assertEqual(manifest["matrix"]["target_count"], 2)
            self.assertEqual(manifest["matrix"]["scenario_count"], 1)
            self.assertEqual(len(manifest["files"]), 7)
            self.assertEqual(live_evidence.validate_evidence_manifest(manifest), [])

    def test_archived_target_matrix_canonical_digest_is_rechecked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            manifest=self.build(root)
            matrix_path=root/"target-matrix.json"
            matrix=json.loads(matrix_path.read_text(encoding="utf-8"))
            matrix["targets"][0]["enabled"]=False
            self.write_json(matrix_path,matrix)
            record=next(item for item in manifest["files"] if item["role"]=="target_matrix")
            import hashlib
            raw=matrix_path.read_bytes()
            record["size_bytes"]=len(raw)
            record["sha256"]=hashlib.sha256(raw).hexdigest()
            manifest["preflight"]["target_matrix_file_sha256"]=record["sha256"]
            manifest["evidence_sha256"]=live_evidence.canonical_sha256(manifest)
            errors=live_evidence.verify_evidence_files(manifest,root)
            self.assertTrue(any("target matrix canonical digest" in item for item in errors))

    def test_archived_preflight_workflow_binding_is_rechecked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            manifest=self.build(root)
            preflight_path=root/"isolated-preflight-report.json"
            preflight=json.loads(preflight_path.read_text(encoding="utf-8"))
            preflight["workflow"]["run_id"]=556
            self.write_json(preflight_path,preflight)
            record=next(item for item in manifest["files"] if item["role"]=="preflight_report")
            import hashlib
            raw=preflight_path.read_bytes()
            record["size_bytes"]=len(raw)
            record["sha256"]=hashlib.sha256(raw).hexdigest()
            manifest["preflight"]["report_sha256"]=record["sha256"]
            manifest["evidence_sha256"]=live_evidence.canonical_sha256(manifest)
            errors=live_evidence.verify_evidence_files(manifest,root)
            self.assertTrue(any("workflow context" in item for item in errors))

    def test_rejects_non_master_or_untrusted_workflow_context(self):
        with tempfile.TemporaryDirectory() as tmp:
            matrix_run, artifact_dir, matrix_path, report_path = self.build_inputs(Path(tmp))
            with self.assertRaisesRegex(ValueError, "refs/heads/master"):
                register.build_manifest(
                    matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
                    "kai-cn/car-monit-api", "refs/heads/feature", 555, 1,
                    matrix_path, report_path, "e" * 64,
                    {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                )

    def test_rejects_missing_or_mismatched_runtime_deployment_identity(self):
        for mutation in ("missing", "build_ref", "digest"):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as tmp:
                root=Path(tmp)
                matrix_run,artifact_dir,matrix_path,report_path=self.build_inputs(root)
                artifact_path=artifact_dir/"java.json"
                artifact=json.loads(artifact_path.read_text(encoding="utf-8"))
                if mutation=="missing":
                    artifact.pop("deployment_identity")
                elif mutation=="build_ref":
                    artifact["deployment_identity"]["build_ref"]="c"*40
                else:
                    artifact["deployment_identity"]["identity_sha256"]="f"*64
                artifact_path.write_text(json.dumps(artifact),encoding="utf-8")
                with self.assertRaisesRegex(ValueError,"deployment identity"):
                    register.build_manifest(
                        matrix_run,artifact_dir,"c"*40,"behavior-spec-isolated",
                        "kai-cn/car-monit-api","refs/heads/master",555,1,
                        matrix_path,report_path,"e"*64,
                        {"HTTP-001":{"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                    )

    def test_registration_rejects_mutable_build_tag_even_with_matching_identity_digest(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            matrix_run,artifact_dir,matrix_path,report_path=self.build_inputs(root)
            artifact_path=artifact_dir/"java.json"
            artifact=json.loads(artifact_path.read_text(encoding="utf-8"))
            artifact["build_ref"]="release-2026.11.29"
            identity_payload={
                "schema_version":"1.0.0",
                "environment_id":"behavior-spec-isolated",
                "variant":"java",
                "build_ref":"release-2026.11.29"
            }
            artifact["deployment_identity"]={
                **identity_payload,"status":"VERIFIED",
                "identity_sha256":live_evidence.canonical_sha256(identity_payload)
            }
            artifact_path.write_text(json.dumps(artifact),encoding="utf-8")
            with self.assertRaisesRegex(ValueError,"full Git commit SHA or SHA-256 digest"):
                register.build_manifest(
                    matrix_run,artifact_dir,"c"*40,"behavior-spec-isolated",
                    "kai-cn/car-monit-api","refs/heads/master",555,1,
                    matrix_path,report_path,"e"*64,
                    {"HTTP-001":{"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                )

    def test_rejects_blocking_comparison(self):
        with tempfile.TemporaryDirectory() as tmp:
            matrix_run, artifact_dir, matrix_path, report_path = self.build_inputs(Path(tmp))
            matrix_run["comparison"]["blocking_count"] = 1
            with self.assertRaisesRegex(ValueError, "blocking verdicts"):
                register.build_manifest(
                    matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
                    "kai-cn/car-monit-api", "refs/heads/master", 555, 1,
                    matrix_path, report_path, "e" * 64,
                    {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                )



    def test_downloaded_artifact_hashes_are_rechecked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = self.build(root)
            self.assertEqual(live_evidence.verify_evidence_files(manifest, root), [])
            (root / "probes" / "java.json").write_text("tampered", encoding="utf-8")
            errors = live_evidence.verify_evidence_files(manifest, root)
            self.assertTrue(any("SHA-256 mismatch" in item for item in errors))

    def test_rejects_probe_method_or_route_changed_from_approved_catalog(self):
        for field, value, message in (
            ("method", "POST", "HTTP method does not match"),
            ("endpoint", "/v1/other", "route template does not match")
        ):
            with self.subTest(field=field), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                matrix_run, artifact_dir, matrix_path, report_path = self.build_inputs(root)
                artifact_path = artifact_dir / "java.json"
                artifact = json.loads(artifact_path.read_text(encoding="utf-8"))
                artifact["endpoints"][0][field] = value
                artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, message):
                    register.build_manifest(
                        matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
                        "kai-cn/car-monit-api", "refs/heads/master", 555, 1,
                        matrix_path, report_path, "e" * 64,
                        {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                    )

    def test_rejects_insufficient_stability_samples(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            matrix_run, artifact_dir, matrix_path, report_path = self.build_inputs(root)
            artifact_path = artifact_dir / "java.json"
            artifact = json.loads(artifact_path.read_text(encoding="utf-8"))
            artifact["endpoints"][0]["stability_samples"].pop()
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "sample count does not match"):
                register.build_manifest(
                    matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
                    "kai-cn/car-monit-api", "refs/heads/master", 555, 1,
                    matrix_path, report_path, "e" * 64,
                    {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                )

    def test_rejects_nonempty_body_even_when_preview_flag_is_false(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            matrix_run, artifact_dir, matrix_path, report_path = self.build_inputs(root)
            artifact_path = artifact_dir / "java.json"
            artifact = json.loads(artifact_path.read_text(encoding="utf-8"))
            artifact["endpoints"][0]["body"] = "sensitive response body"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "response body preview"):
                register.build_manifest(
                    matrix_run, artifact_dir, "c" * 40, "behavior-spec-isolated",
                    "kai-cn/car-monit-api", "refs/heads/master", 555, 1,
                    matrix_path, report_path, "e" * 64,
                    {"HTTP-001": {"behavior_id":"HTTP-001","method":"GET","path":"/v1/ping"}}
                )

    def test_rejects_response_preview_and_cross_target_coverage_gap(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError, "body preview"):
                self.build(Path(tmp), preview=True)
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError, "not enabled in the approved catalog"):
                self.build(Path(tmp), mismatch=True)


if __name__ == "__main__":
    unittest.main()
