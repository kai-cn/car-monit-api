import importlib.util
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("matrix_probe", ROOT / "runner" / "matrix_probe.py")
matrix = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(matrix)


class MatrixProbeTests(unittest.TestCase):
    def target(self, variant, env):
        return {"variant": variant, "base_url_env": env, "enabled": True,
                "allow_remote": False, "allow_write": False, "allow_write_repeat": False,
                "allow_response_preview": False}

    def fake_build_identity(self, base_url, variant, build_ref, environment_id, timeout=10):
        return {
            "schema_version":"1.0.0","verified":True,
            "path":"/.well-known/behavior-spec-build","http_status":200,
            "variant":variant,"build_ref":build_ref,
            "environment_id":environment_id,"identity_sha256":"a"*64
        }

    def catalog(self, scenarios):
        return {"schema_version": "1.0.0", "catalog_id": "matrix-test", "scenarios": scenarios}

    def scenario(self, method="GET"):
        return {"behavior_id": "HTTP-MATRIX-001", "domain": "diagnostics",
                "title": "health endpoint", "description": "synthetic test scenario",
                "method": method, "path": "/health", "risk": "low", "source": "FIXED_EXPECTATION",
                "oracle_record": {"behavior_id":"HTTP-MATRIX-001","source":"FIXED_EXPECTATION",
                                  "evidence":["behavior-spec/tests/test_matrix_probe.py"],
                                  "fixture_id":"synthetic-health-v1","reviewer":"behavior-spec-test-suite",
                                  "decision_id":"DEC-TEST-001","approved":True,
                                  "approved_at":"2026-01-01T00:00:00Z"},
                "fixture_ref":"behavior-spec/fixtures/synthetic-health-v1.json",
                "capture_body_preview": False,
                "assertions": {"status": 200, "body_mode": "json"},
                "comparison": {"mode": "exact", "ignore_json_paths": []},
                "query": {}, "headers": {}, "body": None, "repeat": 3 if method in {"GET","HEAD","OPTIONS"} else 1, "enabled": True}

    def test_requires_two_enabled_targets(self):
        with self.assertRaisesRegex(ValueError, "at least two"):
            matrix.run_matrix(self.catalog([self.scenario()]),
                              [self.target("java", "JAVA_URL")], tempfile.mkdtemp())

    def test_empty_catalog_is_not_green(self):
        with self.assertRaisesRegex(ValueError, "zero enabled"):
            matrix.run_matrix(self.catalog([]),
                              [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                              tempfile.mkdtemp())

    def test_remote_target_requires_both_opt_ins(self):
        with patch.dict(os.environ, {"JAVA_URL": "https://example.invalid", "GO_URL": "http://127.0.0.1"}):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([self.scenario()]),
                                            [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                                            tempfile.mkdtemp())
        send.assert_not_called()
        self.assertFalse(summary["complete"])
        self.assertTrue(any("remote target refused" in item for item in summary["failures"]))

    def test_remote_target_requires_https_even_with_explicit_opt_in(self):
        with patch.dict(os.environ,{"JAVA_URL":"http://java.example.invalid","GO_URL":"https://go.example.invalid","BEHAVIOR_SPEC_ALLOWED_HOSTS":"java.example.invalid,go.example.invalid"}):
            with patch.object(matrix.scenario_probe,"run_scenario") as send:
                summary=matrix.run_matrix(
                    self.catalog([self.scenario()]),
                    [dict(self.target("java","JAVA_URL"),allow_remote=True),
                     dict(self.target("go","GO_URL"),allow_remote=True)],
                    tempfile.mkdtemp(),allow_remote=True
                )
        self.assertFalse(summary["complete"])
        self.assertTrue(any("remote target base URL must use HTTPS" in item for item in summary["failures"]))
        send.assert_not_called()

    def test_missing_later_target_url_prevents_all_requests(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1"}, clear=True):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([self.scenario()]), targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("GO_URL is not set" in item for item in summary["failures"]))
        send.assert_not_called()

    def test_remote_targets_require_https_even_when_explicitly_opted_in(self):
        with self.assertRaisesRegex(ValueError,"must use HTTPS"):
            matrix.validate_base_url("http://staging.example.com",True)
        matrix.validate_base_url("https://staging.example.com",True)
        matrix.validate_base_url("http://127.0.0.1:8080",False)
        with self.assertRaisesRegex(ValueError,"remote target refused"):
            matrix.validate_base_url("https://staging.example.com",False)

    def test_live_remote_targets_require_exact_protected_host_allowlist(self):
        java={"variant":"java"}
        go={"variant":"go"}
        prepared=[
            (java,"https://java-staging.example.com"),
            (go,"https://go-staging.example.com:8443")
        ]
        allowed={"BEHAVIOR_SPEC_ALLOWED_HOSTS":"java-staging.example.com,go-staging.example.com"}
        self.assertEqual(matrix.validate_live_target_hosts(prepared,allowed),[])
        self.assertTrue(any("BEHAVIOR_SPEC_ALLOWED_HOSTS is required" in item
                            for item in matrix.validate_live_target_hosts(prepared,{})))
        mismatch={"BEHAVIOR_SPEC_ALLOWED_HOSTS":"java-staging.example.com"}
        self.assertTrue(any("not present" in item
                            for item in matrix.validate_live_target_hosts(prepared,mismatch)))
        wildcard={"BEHAVIOR_SPEC_ALLOWED_HOSTS":"*.example.com"}
        self.assertTrue(any("invalid hostname" in item
                            for item in matrix.validate_live_target_hosts(prepared,wildcard)))
        loopback=[(java,"http://127.0.0.1:8080"),(go,"http://localhost:8081")]
        self.assertTrue(any("loopback targets require explicit local-test opt-in" in item
                            for item in matrix.validate_live_target_hosts(loopback,{})))
        self.assertEqual(matrix.validate_live_target_hosts(
            loopback,{"BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true"}
        ),[])

    def test_live_preflight_requires_environment_id_and_immutable_build_refs(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        valid={
            "BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-01",
            "BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"sha256:"+"a"*64,
            "BEHAVIOR_SPEC_GO_BUILD_REF":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
        self.assertEqual(matrix.validate_live_environment(targets,valid),[])
        missing=dict(valid)
        del missing["BEHAVIOR_SPEC_GO_BUILD_REF"]
        errors=matrix.validate_live_environment(targets,missing)
        self.assertTrue(any("BEHAVIOR_SPEC_GO_BUILD_REF is not set" in item for item in errors))
        invalid=dict(valid,BEHAVIOR_SPEC_ENVIRONMENT_ID=" ")
        self.assertTrue(any("valid non-secret environment identifier" in item
                            for item in matrix.validate_live_environment(targets,invalid)))
        mutable=dict(valid,BEHAVIOR_SPEC_JAVA_BUILD_REF="latest")
        self.assertTrue(any("full Git commit SHA or sha256 image digest" in item
                            for item in matrix.validate_live_environment(targets,mutable)))
        movable_tag=dict(valid,BEHAVIOR_SPEC_JAVA_BUILD_REF="release-2026.11.29")
        self.assertTrue(any("full Git commit SHA or sha256 image digest" in item
                            for item in matrix.validate_live_environment(targets,movable_tag)))

    def test_runtime_identity_schema_is_the_language_neutral_target_contract(self):
        schema=matrix.IDENTITY_SCHEMA
        target_matrix=json.loads(
            (matrix.REPO_ROOT/"behavior-spec"/"adapters"/"target-matrix.json").read_text(encoding="utf-8")
        )
        self.assertFalse(schema["additionalProperties"])
        self.assertEqual(
            schema["required"],
            ["schema_version","environment_id","variant","build_ref"]
        )
        self.assertEqual(
            schema["properties"]["variant"]["enum"],
            [target["variant"] for target in target_matrix["targets"]]
        )
        self.assertEqual(
            matrix.ENVIRONMENT_ID_RE.pattern,
            schema["properties"]["environment_id"]["pattern"]
        )
        self.assertEqual(
            [item.pattern for item in matrix._BUILD_REF_PATTERNS],
            [item["pattern"] for item in schema["properties"]["build_ref"]["oneOf"]]
        )

    def test_runtime_identity_endpoint_must_match_pinned_environment_and_build(self):
        payload={
            "schema_version":"1.0.0","environment_id":"isolated-staging-01",
            "variant":"java","build_ref":"a"*40
        }
        class Response:
            status=200
            headers={"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store"}
            def __enter__(self): return self
            def __exit__(self,*args): return False
            def read(self,limit): return json.dumps(payload).encode("utf-8")
        class Opener:
            def open(self,request,timeout):
                self.request=request
                self.timeout=timeout
                return Response()
        opener=Opener()
        with patch.object(matrix.urllib.request,"build_opener",return_value=opener):
            result=matrix.verify_target_identity(
                "https://java.example.invalid/api/v1","java","isolated-staging-01","a"*40,timeout=3
            )
        self.assertEqual(result["status"],"VERIFIED")
        self.assertEqual(result["identity_sha256"],matrix.hashlib.sha256(
            json.dumps(payload,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")
        ).hexdigest())
        self.assertEqual(opener.request.get_method(),"GET")
        self.assertEqual(opener.request.full_url,"https://java.example.invalid/.well-known/behavior-spec/identity")
        self.assertIsNone(opener.request.get_header("Authorization"))
        self.assertEqual(opener.timeout,3)

    def test_runtime_identity_endpoint_must_disable_caching(self):
        payload={
            "schema_version":"1.0.0","environment_id":"isolated-staging-01",
            "variant":"java","build_ref":"a"*40
        }
        class Response:
            status=200
            headers={"Content-Type":"application/json","Cache-Control":"public, max-age=60"}
            def __enter__(self): return self
            def __exit__(self,*args): return False
            def read(self,limit): return json.dumps(payload).encode("utf-8")
        class Opener:
            def open(self,request,timeout): return Response()
        with patch.object(matrix.urllib.request,"build_opener",return_value=Opener()):
            with self.assertRaisesRegex(ValueError,"Cache-Control: no-store"):
                matrix.verify_target_identity("https://java.example.invalid","java","isolated-staging-01","a"*40)

    def test_runtime_identity_mismatch_and_redirect_fail_closed(self):
        payload={
            "schema_version":"1.0.0","environment_id":"wrong-environment",
            "variant":"java","build_ref":"a"*40
        }
        class Response:
            status=200
            headers={"Content-Type":"application/json","Cache-Control":"no-store"}
            def __enter__(self): return self
            def __exit__(self,*args): return False
            def read(self,limit): return json.dumps(payload).encode("utf-8")
        class Opener:
            def open(self,request,timeout): return Response()
        with patch.object(matrix.urllib.request,"build_opener",return_value=Opener()):
            with self.assertRaisesRegex(ValueError,"environment_id"):
                matrix.verify_target_identity("https://java.example.invalid","java","isolated-staging-01","a"*40)
        class RedirectOpener:
            def open(self,request,timeout):
                raise matrix.urllib.error.HTTPError(
                    "https://java.example.invalid/.well-known/behavior-spec/identity",
                    302,"redirect",{},None
                )
        with patch.object(matrix.urllib.request,"build_opener",return_value=RedirectOpener()):
            with self.assertRaisesRegex(ValueError,"deployment identity request failed"):
                matrix.verify_target_identity("https://java.example.invalid","java","isolated-staging-01","a"*40)

    def test_runtime_identity_mismatch_prevents_all_behavior_requests(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        for target in targets:
            target["allow_remote"]=True
        env={
            "JAVA_URL":"https://java.example.invalid","GO_URL":"https://go.example.invalid",
            "BEHAVIOR_SPEC_ALLOWED_HOSTS":"java.example.invalid,go.example.invalid",
            "BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-01",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"a"*40,
            "BEHAVIOR_SPEC_GO_BUILD_REF":"b"*40
        }
        def identity(base_url,variant,environment_id,build_ref,timeout):
            if variant=="go":
                raise ValueError("deployment identity build_ref does not match")
            return {"schema_version":"1.0.0","status":"VERIFIED",
                    "environment_id":environment_id,"variant":variant,
                    "build_ref":build_ref,"identity_sha256":"c"*64}
        with patch.dict(os.environ,env,clear=True), \
             patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=self.fake_build_identity), \
             patch.object(matrix,"verify_target_identity",side_effect=identity), \
             patch.object(matrix.scenario_probe,"run_scenario") as send:
            summary=matrix.run_matrix(
                self.catalog([self.scenario()]),targets,tempfile.mkdtemp(),allow_remote=True
            )
        self.assertFalse(summary["complete"])
        self.assertTrue(any("deployment identity preflight failed" in item for item in summary["failures"]))
        send.assert_not_called()

    def test_verified_runtime_identity_is_written_to_target_probe_artifact(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        for target in targets:
            target["allow_remote"]=True
        env={
            "JAVA_URL":"https://java.example.invalid","GO_URL":"https://go.example.invalid",
            "BEHAVIOR_SPEC_ALLOWED_HOSTS":"java.example.invalid,go.example.invalid",
            "BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-01",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"a"*40,
            "BEHAVIOR_SPEC_GO_BUILD_REF":"b"*40
        }
        def identity(base_url,variant,environment_id,build_ref,timeout):
            return {"schema_version":"1.0.0","status":"VERIFIED",
                    "environment_id":environment_id,"variant":variant,
                    "build_ref":build_ref,"identity_sha256":"c"*64}
        with tempfile.TemporaryDirectory() as tmp, \
             patch.dict(os.environ,env,clear=True), \
             patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=self.fake_build_identity), \
             patch.object(matrix,"verify_target_identity",side_effect=identity), \
             patch.object(matrix.scenario_probe,"run_scenario",return_value={
                 "endpoints":[{"behavior_id":"HTTP-MATRIX-001","method":"GET","endpoint":"/health"}]
             }):
            summary=matrix.run_matrix(
                self.catalog([self.scenario()]),targets,tmp,allow_remote=True
            )
            self.assertTrue(summary["complete"],summary["failures"])
            for variant in ("java","go"):
                artifact=json.loads((Path(tmp)/f"{variant}.json").read_text(encoding="utf-8"))
                self.assertEqual(artifact["deployment_identity"]["status"],"VERIFIED")
                self.assertEqual(artifact["deployment_identity"]["build_ref"],env[f"BEHAVIOR_SPEC_{variant.upper()}_BUILD_REF"])

    def test_missing_deployment_build_ref_blocks_all_http_requests(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        env={
            "JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1",
            "BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-01",
            "BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        }
        with patch.dict(os.environ,env,clear=True):
            with patch.object(matrix.scenario_probe,"run_scenario") as send:
                summary=matrix.run_matrix(self.catalog([self.scenario()]),targets,tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("BEHAVIOR_SPEC_GO_BUILD_REF is not set" in item
                            for item in summary["failures"]))
        send.assert_not_called()

    def test_partial_live_environment_configuration_fails_closed(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        env={
            "JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "BEHAVIOR_SPEC_GO_BUILD_REF":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
        with patch.dict(os.environ,env,clear=True):
            with patch.object(matrix.scenario_probe,"run_scenario") as send:
                summary=matrix.run_matrix(self.catalog([self.scenario()]),targets,tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("BEHAVIOR_SPEC_ENVIRONMENT_ID is not set" in item
                            for item in summary["failures"]))
        send.assert_not_called()

    def test_runtime_build_identity_mismatch_blocks_all_business_requests(self):
        targets=[self.target("java","JAVA_URL"),self.target("go","GO_URL")]
        env={
            "JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1",
            "BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-01",
            "BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true",
            "BEHAVIOR_SPEC_JAVA_BUILD_REF":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "BEHAVIOR_SPEC_GO_BUILD_REF":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
        def verify(base_url,variant,build_ref,environment_id,timeout=10):
            if variant=="go":
                raise ValueError("deployed build identity build_ref does not match the expected value")
            return self.fake_build_identity(base_url,variant,build_ref,environment_id,timeout)
        with patch.dict(os.environ,env,clear=True):
            with patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=verify):
                with patch.object(matrix.scenario_probe,"run_scenario") as send:
                    summary=matrix.run_matrix(self.catalog([self.scenario()]),targets,tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("go: deployed build identity preflight failed" in item
                            for item in summary["failures"]))
        send.assert_not_called()

    def test_write_requires_cli_and_target_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario("POST")
        scenario["repeat"] = 1
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        send.assert_not_called()
        self.assertTrue(any("write scenario requires" in item for item in summary["failures"]))

    def test_repeated_write_requires_three_way_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        for target in targets:
            target["allow_write"] = True
            target["allow_write_repeat"] = False
        scenario = self.scenario("POST")
        scenario.update(repeat=2, repeat_safe=True)
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_write=True, allow_write_repeat=False)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("repeated write requires" in item for item in summary["failures"]))

    def test_repeated_write_requires_explicit_second_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        for target in targets:
            target["allow_write"] = True
        scenario = self.scenario("POST")
        scenario.update(repeat=3, repeat_safe=True)
        with patch.dict(os.environ, {"JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_write=True, allow_write_repeat=False)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("allow-write-repeat" in item for item in summary["failures"]))

    def test_repository_target_matrix_template_has_seven_disabled_variants(self):
        template = json.loads((ROOT / "adapters/target-matrix.example.json").read_text(encoding="utf-8"))
        self.assertEqual(matrix.validate_targets(template), [])
        self.assertEqual(len(template["targets"]), 7)
        self.assertTrue(all(not target["enabled"] for target in template["targets"]))
        self.assertTrue(all(target["side_effect_manifest_dir"].endswith("/" + target["variant"])
                            for target in template["targets"]))

    def test_target_matrix_rejects_unknown_fields_and_non_boolean_flags(self):
        target = self.target("java", "JAVA_URL")
        target["allow_remote"] = 1
        target["token"] = "must-not-be-stored"
        target["side_effect_manifest_dir"] = "../secrets"
        errors = matrix.validate_targets({"schema_version":"1.0.0","targets":[target]})
        self.assertTrue(any("unsupported field: token" in item for item in errors))
        self.assertTrue(any("allow_remote must be boolean" in item for item in errors))
        self.assertTrue(any("side_effect_manifest_dir" in item for item in errors))

    def test_response_preview_requires_target_and_cli_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario()
        scenario["capture_body_preview"] = True
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_response_preview=True)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("target allow_response_preview=true" in item for item in summary["failures"]))

    def test_matrix_target_manifest_rejects_duplicate_variant(self):
        config = {"schema_version": "1.0.0", "targets": [
            self.target("java", "JAVA_URL"), self.target("java", "OTHER_URL")]}
        self.assertTrue(any("duplicate" in item for item in matrix.validate_targets(config)))


    def test_side_effect_scenario_requires_target_manifest_before_requests(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario()
        scenario["assertions"]["side_effects"] = [
            {"system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}}
        ]
        with patch.dict(os.environ, {"JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1"}):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("side_effect_manifest_dir" in item for item in summary["failures"]))
        send.assert_not_called()

    def test_side_effect_snapshots_wrap_each_target_scenario(self):
        with tempfile.TemporaryDirectory() as temp:
            repo_root = Path(temp)
            collector_root = repo_root / "behavior-spec" / "fixtures" / "collectors"
            targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
            for target in targets:
                directory = collector_root / target["variant"]
                directory.mkdir(parents=True)
                target["side_effect_manifest_dir"] = (
                    "behavior-spec/fixtures/collectors/" + target["variant"]
                )
                manifest = {
                    "schema_version":"1.0.0",
                    "behavior_id":"HTTP-MATRIX-001",
                    "fixture_id":"synthetic-health-v1",
                    "environment_id":"ci-isolated",
                    "digest_key_env":"BEHAVIOR_SPEC_DIGEST_KEY",
                    "scopes":[{
                        "system":"gaussdb","scope":"db:synthetic",
                        "dsn_env":"BEHAVIOR_SPEC_GAUSSDB_DSN",
                        "table":"public.synthetic_fixture","namespace_column":"fixture_id",
                        "namespace_env":"BEHAVIOR_SPEC_FIXTURE_ID",
                        "columns":["id"],"order_by":["id"]
                    }]
                }
                (directory / "HTTP-MATRIX-001.json").write_text(
                    json.dumps(manifest), encoding="utf-8"
                )
            scenario = self.scenario()
            scenario["assertions"]["side_effects"] = [
                {"system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}}
            ]
            calls = []
            def fake_collect(manifest, phase):
                calls.append((manifest["behavior_id"], phase))
                return {
                    "schema_version":"1.0.0","phase":phase,
                    "behavior_id":manifest["behavior_id"],"fixture_id":manifest["fixture_id"],
                    "environment_id":manifest["environment_id"],
                    "side_effects":[{
                        "system":"gaussdb","scope":"db:synthetic",
                        "metrics":{"row_count":0 if phase=="before" else 1,
                                   "digest":"a"*64 if phase=="before" else "b"*64}
                    }]
                }
            def fake_probe(scenario, base_url, variant, **kwargs):
                sample={"status":200,"sha256_full":"0"*64,"error":None}
                return {"schema_version":"1.0.0","variant":variant,"mode":"full","endpoints":[{
                    "behavior_id":scenario["behavior_id"],"method":"GET","endpoint":"/health",
                    "status":200,"bytes":2,"sha256_full":"0"*64,"body":"","body_truncated":False,
                    "error":None,"headers":{},"stable":True,"stability_samples":[sample,sample,sample],
                    "side_effects":[]
                }]}
            env={
                "JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1",
                "BEHAVIOR_SPEC_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true",
                "BEHAVIOR_SPEC_JAVA_BUILD_REF":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                "BEHAVIOR_SPEC_GO_BUILD_REF":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                "BEHAVIOR_SPEC_DIGEST_KEY":"k"*32,
                "BEHAVIOR_SPEC_GAUSSDB_DSN":"postgresql://fixture.invalid/db",
                "BEHAVIOR_SPEC_FIXTURE_ID":"synthetic-health-v1"
            }
            out=Path(temp)/"artifacts"
            with patch.object(matrix,"REPO_ROOT",repo_root), patch.object(matrix,"COLLECTOR_ROOT",collector_root):
                with patch.dict(os.environ,env,clear=True):
                    with patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=self.fake_build_identity):
                        with patch.object(matrix.collect_side_effects,"collect",side_effect=fake_collect):
                            with patch.object(matrix.scenario_probe,"run_scenario",side_effect=fake_probe):
                                summary=matrix.run_matrix(self.catalog([scenario]),targets,str(out))
            self.assertTrue(summary["complete"], summary["failures"])
            self.assertEqual(len(calls),6)
            for variant in ("java","go"):
                artifact=json.loads((out/f"{variant}.json").read_text(encoding="utf-8"))
                evidence=artifact["endpoints"][0]["side_effects"][0]
                self.assertEqual(evidence["system"],"gaussdb")
                self.assertEqual(evidence["delta"]["row_count"],1)
                self.assertEqual(evidence["delta"]["before_digest"],"a"*64)
                self.assertEqual(evidence["delta"]["after_digest"],"b"*64)


    def test_collector_secret_map_rejects_unreferenced_names(self):
        with patch.dict(os.environ, {
            "BEHAVIOR_SPEC_COLLECTOR_ENV_JSON": json.dumps({"UNUSED_SECRET":"not-for-this-run"})
        }, clear=True):
            with self.assertRaisesRegex(ValueError, "unreferenced names"):
                matrix.load_collector_secret_values({"BEHAVIOR_SPEC_GAUSSDB_DSN"})

    def test_collector_secret_map_accepts_only_referenced_names(self):
        with patch.dict(os.environ, {
            "BEHAVIOR_SPEC_COLLECTOR_ENV_JSON": json.dumps({"BEHAVIOR_SPEC_GAUSSDB_DSN":"postgresql://synthetic.invalid/db"})
        }, clear=True):
            values = matrix.load_collector_secret_values({"BEHAVIOR_SPEC_GAUSSDB_DSN"})
        self.assertEqual(set(values), {"BEHAVIOR_SPEC_GAUSSDB_DSN"})


    def test_local_http_end_to_end_matrix_executes_real_requests_and_compares_artifacts(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                body = b'{"ok":true}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format, *args):
                return

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            base_url = f"http://127.0.0.1:{server.server_port}"
            targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
            scenario = self.scenario()
            scenario["assertions"] = {"status": 200, "body_mode": "observe"}
            scenario["comparison"] = {"mode": "status_only", "ignore_json_paths": []}
            scenario["capture_body_preview"] = False
            with tempfile.TemporaryDirectory() as output:
                with patch.dict(os.environ, {
                    "JAVA_URL": base_url,
                    "GO_URL": base_url,
                    "BEHAVIOR_SPEC_ENVIRONMENT_ID": "local-matrix-e2e",
                    "BEHAVIOR_SPEC_ALLOW_LOOPBACK": "true",
                    "BEHAVIOR_SPEC_JAVA_BUILD_REF": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    "BEHAVIOR_SPEC_GO_BUILD_REF": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
                }, clear=True):
                    with patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=self.fake_build_identity):
                        summary = matrix.run_matrix(
                            self.catalog([scenario]), targets, output, timeout=3
                        )
                self.assertTrue(summary["complete"], summary["failures"])
                self.assertEqual(summary["scenario_count"], 1)
                self.assertEqual(summary["target_count"], 2)
                for variant in ("java", "go"):
                    artifact = json.loads((Path(output) / f"{variant}.json").read_text(encoding="utf-8"))
                    endpoint = artifact["endpoints"][0]
                    self.assertEqual(endpoint["status"], 200)
                    self.assertTrue(endpoint["stable"])
                    self.assertEqual(len(endpoint["stability_samples"]), 3)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=3)


    def test_local_http_matrix_collects_and_compares_side_effect_deltas(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                body = b'{"ok":true}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format, *args):
                return

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            base_url = f"http://127.0.0.1:{server.server_port}"
            targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
            for target in targets:
                target["side_effect_manifest_dir"] = (
                    "behavior-spec/fixtures/collectors/" + target["variant"]
                )
            scenario = self.scenario()
            scenario["assertions"] = {
                "status": 200,
                "body_mode": "observe",
                "side_effects": [{
                    "system":"gaussdb","scope":"db:synthetic",
                    "expected_delta":{"row_count":1}
                }]
            }
            scenario["comparison"] = {"mode":"status_only","ignore_json_paths":[]}
            scenario["capture_body_preview"] = False
            with tempfile.TemporaryDirectory() as temp:
                repo_root = Path(temp)
                collector_root = repo_root / "behavior-spec" / "fixtures" / "collectors"
                for target in targets:
                    directory = collector_root / target["variant"]
                    directory.mkdir(parents=True)
                    manifest = {
                        "schema_version":"1.0.0",
                        "behavior_id":"HTTP-MATRIX-001",
                        "fixture_id":"synthetic-health-v1",
                        "environment_id":"ci-isolated",
                        "digest_key_env":"BEHAVIOR_SPEC_DIGEST_KEY",
                        "scopes":[{
                            "system":"gaussdb","scope":"db:synthetic",
                            "dsn_env":"BEHAVIOR_SPEC_GAUSSDB_DSN",
                            "table":"public.synthetic_fixture",
                            "namespace_column":"fixture_id",
                            "namespace_env":"BEHAVIOR_SPEC_FIXTURE_ID",
                            "columns":["id"],"order_by":["id"]
                        }]
                    }
                    (directory / "HTTP-MATRIX-001.json").write_text(
                        json.dumps(manifest), encoding="utf-8"
                    )
                def fake_collect(manifest, phase):
                    return {
                        "schema_version":"1.0.0","phase":phase,
                        "behavior_id":manifest["behavior_id"],
                        "fixture_id":manifest["fixture_id"],
                        "environment_id":manifest["environment_id"],
                        "side_effects":[{
                            "system":"gaussdb","scope":"db:synthetic",
                            "metrics":{
                                "row_count":0 if phase=="before" else 1,
                                "digest":"a"*64 if phase=="before" else "b"*64
                            }
                        }]
                    }
                env = {
                    "JAVA_URL":base_url,"GO_URL":base_url,
                    "BEHAVIOR_SPEC_ENVIRONMENT_ID":"ci-isolated",
                "BEHAVIOR_SPEC_ALLOW_LOOPBACK":"true",
                    "BEHAVIOR_SPEC_JAVA_BUILD_REF":"cccccccccccccccccccccccccccccccccccccccc",
                    "BEHAVIOR_SPEC_GO_BUILD_REF":"dddddddddddddddddddddddddddddddddddddddd",
                    "BEHAVIOR_SPEC_DIGEST_KEY":"k"*32,
                    "BEHAVIOR_SPEC_GAUSSDB_DSN":"postgresql://synthetic.invalid/db",
                    "BEHAVIOR_SPEC_FIXTURE_ID":"synthetic-health-v1"
                }
                output = repo_root / "artifacts"
                with patch.object(matrix,"REPO_ROOT",repo_root), \
                     patch.object(matrix,"COLLECTOR_ROOT",collector_root), \
                     patch.object(matrix.collect_side_effects,"collect",side_effect=fake_collect), \
                     patch.object(matrix.build_identity,"verify_target_build_identity",side_effect=self.fake_build_identity), \
                     patch.dict(os.environ,env,clear=True):
                    summary = matrix.run_matrix(self.catalog([scenario]),targets,str(output),timeout=3)
                self.assertTrue(summary["complete"],summary["failures"])
                for variant in ("java","go"):
                    artifact=json.loads((output/f"{variant}.json").read_text(encoding="utf-8"))
                    evidence=artifact["endpoints"][0]["side_effects"][0]
                    self.assertEqual(evidence["system"],"gaussdb")
                    self.assertEqual(evidence["delta"]["row_count"],1)
                    self.assertEqual(evidence["delta"]["before_digest"],"a"*64)
                    self.assertEqual(evidence["delta"]["after_digest"],"b"*64)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=3)


if __name__ == "__main__":
    unittest.main()
