import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT=Path(__file__).parents[1]
spec=importlib.util.spec_from_file_location("preflight_isolated_matrix",ROOT/"runner"/"preflight_isolated_matrix.py")
module=importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class IsolatedMatrixPreflightTests(unittest.TestCase):
    def setUp(self):
        self.fake_matrix=SimpleNamespace(
            behavior_compare=SimpleNamespace(validate_catalog=lambda catalog:[]),
            validate_targets=lambda config:[],
            validate_base_url=lambda url,allow_remote:None,
            WRITE_METHODS={"POST","PUT","PATCH","DELETE"},
            load_collector_manifest=lambda target,scenario:{},
            collect_side_effects=SimpleNamespace(
                environment_references=lambda manifest:set(manifest.get("required_environment",[]))
            )
        )
        self.catalog={"scenarios":[{"behavior_id":"ROUTE-001","enabled":True,"method":"GET",
            "repeat":3,"assertions":{"side_effects":[]},"capture_body_preview":False}]}
        self.targets={"targets":[
            {"variant":"java","base_url_env":"JAVA_URL","enabled":True,"allow_remote":True,
             "allow_write":False,"allow_write_repeat":False,"allow_response_preview":False},
            {"variant":"go","base_url_env":"GO_URL","enabled":True,"allow_remote":True,
             "allow_write":False,"allow_write_repeat":False,"allow_response_preview":False}
        ]}
        self.environment={"BEHAVIOR_SPEC_ENVIRONMENT_ID":"isolated-staging-v1",
            "JAVA_URL":"https://java.example.test","GO_URL":"https://go.example.test"}

    def build(self,**kwargs):
        with patch.object(module,"load_matrix_probe",return_value=self.fake_matrix):
            return module.build_preflight(self.catalog,self.targets,self.environment,
                kwargs.get("allow_remote",True),kwargs.get("allow_write",False),
                kwargs.get("allow_write_repeat",False),kwargs.get("allow_response_preview",False),
                "a"*40,"kai-cn/car-monit-api","refs/heads/master",555,1)

    def test_valid_two_target_configuration_is_ready_without_network_calls(self):
        report=self.build()
        self.assertEqual(report["status"],"READY")
        self.assertEqual(report["summary"]["enabled_targets"],2)
        self.assertEqual(report["summary"]["distinct_target_urls"],2)
        self.assertNotIn("java.example.test",str(report))
        self.assertNotIn("isolated-staging-v1",str(report))

    def test_missing_enabled_target_url_blocks_preflight(self):
        del self.environment["GO_URL"]
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertTrue(any("GO_URL" in item for item in report["errors"]))

    def test_duplicate_target_urls_are_rejected(self):
        self.environment["GO_URL"]=self.environment["JAVA_URL"]
        report=self.build()
        self.assertTrue(any("duplicate base URLs" in item for item in report["errors"]))

    def test_equivalent_urls_with_host_case_default_port_and_trailing_slash_are_rejected(self):
        self.environment["JAVA_URL"]="https://api.example.test"
        self.environment["GO_URL"]="https://API.EXAMPLE.TEST:443/"
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertTrue(any("duplicate base URLs" in item for item in report["errors"]))
        self.assertEqual(report["summary"]["distinct_target_urls"],1)

    def test_equivalent_ipv6_literals_are_rejected_as_duplicate_targets(self):
        self.environment["JAVA_URL"]="https://[::1]"
        self.environment["GO_URL"]="https://[0:0:0:0:0:0:0:1]:443/"
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertTrue(any("duplicate base URLs" in item for item in report["errors"]))
        self.assertEqual(report["summary"]["distinct_target_urls"],1)

    def test_side_effect_preflight_requires_every_collector_reference(self):
        self.catalog["scenarios"][0]["assertions"]["side_effects"]=[{
            "system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}
        }]
        manifest={"required_environment":["DIGEST_KEY","DB_DSN","FIXTURE_ID"],
                  "digest_key_env":"DIGEST_KEY"}
        self.fake_matrix.load_collector_manifest=lambda target,scenario:manifest
        self.environment["BEHAVIOR_SPEC_COLLECTOR_ENV_JSON"]='{"DB_DSN":"postgresql://isolated","FIXTURE_ID":"synthetic"}'
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertFalse(report["summary"]["collector_environment_valid"])
        self.assertTrue(any("DIGEST_KEY" in item and "missing required references" in item
                            for item in report["errors"]))

    def test_side_effect_preflight_rejects_unreferenced_collector_values(self):
        self.catalog["scenarios"][0]["assertions"]["side_effects"]=[{
            "system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}
        }]
        manifest={"required_environment":["DIGEST_KEY","DB_DSN"],"digest_key_env":"DIGEST_KEY"}
        self.fake_matrix.load_collector_manifest=lambda target,scenario:manifest
        self.environment["BEHAVIOR_SPEC_COLLECTOR_ENV_JSON"]='{"DIGEST_KEY":"'+("k"*32)+'","DB_DSN":"dsn","UNUSED_SECRET":"value"}'
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertFalse(report["summary"]["collector_environment_valid"])
        self.assertTrue(any("unreferenced names" in item and "UNUSED_SECRET" in item
                            for item in report["errors"]))

    def test_side_effect_preflight_accepts_complete_referenced_collector_values(self):
        self.catalog["scenarios"][0]["assertions"]["side_effects"]=[{
            "system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}
        }]
        manifest={"required_environment":["DIGEST_KEY","DB_DSN"],"digest_key_env":"DIGEST_KEY"}
        self.fake_matrix.load_collector_manifest=lambda target,scenario:manifest
        self.environment["BEHAVIOR_SPEC_COLLECTOR_ENV_JSON"]='{"DIGEST_KEY":"'+("k"*32)+'","DB_DSN":"dsn"}'
        report=self.build()
        self.assertEqual(report["status"],"READY")
        self.assertTrue(report["summary"]["collector_environment_valid"])

    def test_weak_process_digest_key_overrides_strong_collector_json_value(self):
        self.catalog["scenarios"][0]["assertions"]["side_effects"]=[{
            "system":"gaussdb","scope":"db:synthetic","expected_delta":{"row_count":1}
        }]
        manifest={"required_environment":["DIGEST_KEY","DB_DSN"],
                  "digest_key_env":"DIGEST_KEY"}
        self.fake_matrix.load_collector_manifest=lambda target,scenario:manifest
        self.environment["DIGEST_KEY"]="short"
        self.environment["BEHAVIOR_SPEC_COLLECTOR_ENV_JSON"]='{"DIGEST_KEY":"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk","DB_DSN":"postgresql://isolated"}'
        report=self.build()
        self.assertEqual(report["status"],"NOT_READY")
        self.assertTrue(any("DIGEST_KEY" in item and "at least 32 UTF-8 bytes" in item
                            for item in report["errors"]))

    def test_remote_http_url_is_rejected(self):
        self.environment["GO_URL"]="http://go.example.test"
        report=self.build()
        self.assertTrue(any("must use HTTPS" in item for item in report["errors"]))

    def test_write_requires_workflow_and_target_opt_in(self):
        self.catalog["scenarios"][0]["method"]="POST"
        report=self.build(allow_write=False)
        self.assertTrue(any("workflow allow_write" in item for item in report["errors"]))
        self.assertTrue(any("every enabled target" in item for item in report["errors"]))

    def test_response_preview_requires_workflow_and_target_opt_in(self):
        self.catalog["scenarios"][0]["capture_body_preview"]=True
        report=self.build(allow_response_preview=False)
        self.assertTrue(any("response preview requires workflow approval" in item for item in report["errors"]))

    def test_missing_environment_identity_blocks_preflight(self):
        del self.environment["BEHAVIOR_SPEC_ENVIRONMENT_ID"]
        report=self.build()
        self.assertTrue(any("BEHAVIOR_SPEC_ENVIRONMENT_ID" in item for item in report["errors"]))

if __name__=="__main__":
    unittest.main()
