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
            load_collector_manifest=lambda target,scenario:{}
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
