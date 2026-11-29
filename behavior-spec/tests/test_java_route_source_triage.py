import hashlib
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "runner"))
import triage_java_route_source_gaps as triage


class JavaRouteSourceTriageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.backend_root = Path(self.temp.name)
        source_path = self.backend_root / "src" / "FwqjcxxController.java"
        source_path.parent.mkdir(parents=True)
        source_path.write_text('@GetMapping("/list")\npublic Object list() { return null; }\n', encoding="utf-8")
        self.addCleanup(self.temp.cleanup)
        self.revision="a"*40
        self.inventory={
            "schema_version":"1.0.0",
            "source_repository":"kai-cn/car-monit-backend",
            "source_revision":self.revision,
            "routes":[],
            "java_routes":[
                {
                    "method":"GET","path":"/base/fwqjcxx/list",
                    "source_file":"src/FwqjcxxController.java",
                    "package":"example","controller":"FwqjcxxController",
                    "method_name":"list","source_line":44,
                    "mapping_annotation":"GetMapping"
                },
                {
                    "method":"POST","path":"/base/fwqjcxx",
                    "source_file":"src/FwqjcxxController.java",
                    "package":"example","controller":"FwqjcxxController",
                    "method_name":"add","source_line":88,
                    "mapping_annotation":"PostMapping"
                }
            ]
        }
        self.queue={
            "schema_version":"1.0.0",
            "source_repository":"kai-cn/car-monit-backend",
            "source_revision":self.revision,
            "review_items":[{
                "review_id":"JAVA-SOURCE-ROUTE-001",
                "behavior_id":"ROUTE-001",
                "method":"GET","path":"/base/fwqjcxx/listAll",
                "source_match_status":"JAVA_SOURCE_NOT_FOUND"
            }]
        }
        self.queue["route_inventory_sha256"]=triage.canonical_sha256(self.inventory)

    def test_candidate_ranking_is_explanatory_and_never_approves(self):
        report=triage.build_report(self.inventory,self.queue,backend_root=self.backend_root)
        item=report["reviews"][0]
        self.assertEqual(report["status"],"SUGGESTIONS_ONLY")
        self.assertEqual(item["review_status"],"PENDING")
        self.assertEqual(item["decision_effect"],"NONE_SUGGESTIONS_ONLY")
        self.assertEqual(report["summary"]["approved_mappings"],0)
        self.assertEqual(item["top_candidates"][0]["method_name"],"list")
        self.assertRegex(item["top_candidates"][0]["matched_source_id"],r"^[0-9a-f]{64}$")
        self.assertEqual(item["top_candidates"][0]["similarity_band"],"HIGH_SIMILARITY")
        self.assertTrue(item["top_candidates"][0]["reasons"])

    def test_http_method_mismatch_is_not_suggested(self):
        queue=dict(self.queue)
        queue["review_items"]=[dict(self.queue["review_items"][0],method="DELETE")]
        report=triage.build_report(self.inventory,queue,backend_root=self.backend_root)
        self.assertEqual(report["reviews"][0]["candidate_count"],0)
        self.assertEqual(report["summary"]["approved_mappings"],0)

    def test_stale_review_queue_inventory_digest_is_rejected(self):
        queue=dict(self.queue,route_inventory_sha256="f"*64)
        with self.assertRaisesRegex(ValueError,"does not match"):
            triage.build_report(self.inventory,queue)

    def test_candidate_order_is_deterministic(self):
        first=triage.build_report(self.inventory,self.queue,backend_root=self.backend_root)
        second=triage.build_report(self.inventory,self.queue,backend_root=self.backend_root)
        self.assertEqual(first,second)

    def test_markdown_packet_has_reviewable_links_and_explicit_pending_policy(self):
        report=triage.build_report(self.inventory,self.queue,backend_root=self.backend_root)
        rendered=triage.render_markdown(report)
        self.assertIn("\n| Review | Contract route | Candidate Java route |",rendered)
        self.assertIn("PENDING",rendered)
        self.assertIn("suggestions-only review aid",rendered)
        self.assertIn("https://github.com/kai-cn/car-monit-backend/blob/",rendered)
        self.assertNotIn("\\n",rendered)

    def test_candidate_is_bound_to_pinned_file_hash_and_permalink(self):
        report=triage.build_report(self.inventory,self.queue,backend_root=self.backend_root)
        candidate=report["reviews"][0]["top_candidates"][0]
        source=self.backend_root/"src"/"FwqjcxxController.java"
        expected=hashlib.sha256(source.read_bytes()).hexdigest()
        self.assertEqual(candidate["source_file_sha256"],expected)
        self.assertEqual(candidate["source_evidence_status"],"PINNED_FILE_VERIFIED")
        self.assertEqual(
            candidate["source_permalink"],
            "https://github.com/kai-cn/car-monit-backend/blob/" + self.revision
            + "/src/FwqjcxxController.java#L44"
        )

    def test_missing_candidate_source_file_fails_closed(self):
        inventory=dict(self.inventory)
        inventory["java_routes"]=[dict(self.inventory["java_routes"][0],source_file="src/missing.java")]
        queue=dict(self.queue,route_inventory_sha256=triage.canonical_sha256(inventory))
        with self.assertRaisesRegex(ValueError,"source file is missing"):
            triage.build_report(inventory,queue,backend_root=self.backend_root)

    def test_candidate_source_path_traversal_is_rejected(self):
        inventory=dict(self.inventory)
        inventory["java_routes"]=[dict(self.inventory["java_routes"][0],source_file="../outside.java")]
        queue=dict(self.queue,route_inventory_sha256=triage.canonical_sha256(inventory))
        with self.assertRaisesRegex(ValueError,"safe repository-relative path"):
            triage.build_report(inventory,queue,backend_root=self.backend_root)

    def test_cli_writes_json_and_markdown_outputs(self):
        inventory_path=self.backend_root/"inventory.json"
        queue_path=self.backend_root/"queue.json"
        json_output=self.backend_root/"artifacts"/"triage.json"
        markdown_output=self.backend_root/"artifacts"/"triage.md"
        import json
        inventory_path.write_text(json.dumps(self.inventory),encoding="utf-8")
        queue_path.write_text(json.dumps(self.queue),encoding="utf-8")
        argv=[
            "triage_java_route_source_gaps.py",
            "--route-inventory",str(inventory_path),
            "--review-queue",str(queue_path),
            "--backend-root",str(self.backend_root),
            "--output",str(json_output),
            "--markdown-output",str(markdown_output)
        ]
        with patch("sys.argv",argv):
            self.assertEqual(triage.main(),0)
        self.assertTrue(json_output.is_file())
        self.assertTrue(markdown_output.is_file())
        self.assertIn("# Java Route Source Triage",markdown_output.read_text(encoding="utf-8"))

    def test_top_k_is_bounded(self):
        with self.assertRaisesRegex(ValueError,"top_k"):
            triage.build_report(self.inventory,self.queue,top_k=21,backend_root=self.backend_root)

if __name__ == "__main__":
    unittest.main()
