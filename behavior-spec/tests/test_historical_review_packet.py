import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "runner"))
import build_historical_review_packet as packet_builder


class HistoricalReviewPacketTests(unittest.TestCase):
    def setUp(self):
        self.revision="a"*40
        self.repository="kai-cn/car-monit-backend"
        self.drafts={
            "schema_version":"1.0.0",
            "status":"DRAFT_NOT_EXECUTABLE",
            "scenarios":[
                {
                    "behavior_id":"HIST-001","historical_case_id":"case-001",
                    "group":"items","title":"Historical item list",
                    "route_review":"FIXTURE_REQUIRED",
                    "request_template":{
                        "method":"GET","path":"/api/items",
                        "path_params":{},
                        "query":{"page":{"$env":"SYNTHETIC_PAGE"}},
                        "body_present_in_history":False
                    },
                    "unresolved_fixture_fields":["query_value_types"],
                    "execution_ready":False,"enabled":False,
                    "review_notes":["Original query values were discarded."]
                },
                {
                    "behavior_id":"HIST-002","historical_case_id":"case-002",
                    "group":"missing","title":"Unmapped historical route",
                    "route_review":"ROUTE_UNMAPPED",
                    "request_template":{
                        "method":"POST","path":"/api/missing",
                        "path_params":{},"query":{},
                        "body_present_in_history":True
                    },
                    "unresolved_fixture_fields":["route_mapping","body_value_types"],
                    "execution_ready":False,"enabled":False,
                    "review_notes":["Resolve the route and create a synthetic body."]
                }
            ]
        }
        self.seeds={
            "schema_version":"1.0.0",
            "source_case_count":2,
            "cases":[
                {"seed_id":"HIST-001","historical_case_id":"case-001","method":"GET","path":"/api/items"},
                {"seed_id":"HIST-002","historical_case_id":"case-002","method":"POST","path":"/api/missing"}
            ]
        }
        self.route_inventory={
            "schema_version":"1.0.0","source_repository":self.repository,
            "source_revision":self.revision,"routes":[]
        }
        self.behavior_catalog={"schema_version":"1.1.0","scenarios":[]}
        self.source_review={
            "schema_version":"1.0.0","source_repository":self.repository,
            "source_revision":self.revision,"reviews":[
                {"method":"POST","path":"/api/missing","review_status":"PENDING"}
            ]
        }
        self.oracle_report={
            "schema_version":"1.0.0","source_repository":self.repository,
            "source_revision":self.revision,"summary":{"approved_scenarios":0}
        }
        self.oracle_candidate={
            "schema_version":"1.0.0","catalog_id":"candidate","scenarios":[]
        }
        self.ledger={
            "schema_version":"1.0.0","source_repository":self.repository,
            "source_revision":self.revision,
            "reviews":[
                {
                    "behavior_id":"HIST-001","source_match_status":"EXACT_SOURCE_MATCH",
                    "source_review_status":"EXACT_SOURCE_MATCH",
                    "parent_oracle_approved":False,
                    "blocking_reasons":["PARENT_GOLDEN_ROUTE_ORACLE_NOT_APPROVED"],
                    "decision":"PENDING"
                },
                {
                    "behavior_id":"HIST-002","source_match_status":"JAVA_SOURCE_NOT_FOUND",
                    "source_review_status":"PENDING",
                    "parent_oracle_approved":False,
                    "blocking_reasons":["ROUTE_UNMAPPED","PARENT_GOLDEN_ROUTE_ORACLE_NOT_APPROVED"],
                    "decision":"PENDING"
                }
            ]
        }
        self.refresh_hashes()

    def refresh_hashes(self):
        self.ledger.update({
            "historical_drafts_sha256":packet_builder.canonical_sha256(self.drafts),
            "historical_seeds_sha256":packet_builder.canonical_sha256(self.seeds),
            "route_inventory_sha256":packet_builder.canonical_sha256(self.route_inventory),
            "behavior_catalog_sha256":packet_builder.canonical_sha256(self.behavior_catalog),
            "source_review_report_sha256":packet_builder.canonical_sha256(self.source_review),
            "oracle_approval_report_sha256":packet_builder.canonical_sha256(self.oracle_report),
            "oracle_candidate_catalog_sha256":packet_builder.canonical_sha256(self.oracle_candidate)
        })

    def build(self):
        return packet_builder.build_packet(
            self.drafts,self.seeds,self.ledger,self.route_inventory,
            self.behavior_catalog,self.source_review,self.oracle_report,self.oracle_candidate
        )

    def test_packet_is_metadata_only_and_preserves_all_pending_blocks(self):
        packet=self.build()
        self.assertEqual(packet["status"],"PENDING_REVIEW")
        self.assertEqual(packet["summary"]["draft_total"],2)
        self.assertEqual(packet["summary"]["pending_total"],2)
        self.assertEqual(packet["summary"]["by_route_review"]["FIXTURE_REQUIRED"],1)
        self.assertEqual(packet["summary"]["by_route_review"]["ROUTE_UNMAPPED"],1)
        self.assertEqual(packet["summary"]["parent_oracle_approved"],0)
        self.assertEqual(packet["summary"]["scenario_enabled"],0)
        self.assertEqual(packet["summary"]["original_request_values_recovered"],0)
        self.assertEqual(packet["reviews"][0]["query_parameter_names"],["page"])
        self.assertNotIn("SYNTHETIC_PAGE",str(packet["reviews"]))

    def test_markdown_packet_discloses_route_and_fixture_blockers(self):
        rendered=packet_builder.render_markdown(self.build())
        self.assertIn("Original request values and response bodies were not recovered",rendered)
        self.assertIn("HIST-001",rendered)
        self.assertIn("FIXTURE_REQUIRED",rendered)
        self.assertIn("ROUTE_UNMAPPED",rendered)
        self.assertIn("Parent Golden Route Oracle approved: False",rendered)

    def test_stale_ledger_digest_is_rejected(self):
        self.ledger["historical_drafts_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"historical_drafts_sha256"):
            self.build()

    def test_seed_and_draft_route_mismatch_is_rejected(self):
        self.drafts["scenarios"][0]["request_template"]["path"]="/api/changed"
        self.refresh_hashes()
        with self.assertRaisesRegex(ValueError,"seed and draft metadata differ"):
            self.build()

    def test_approved_or_enabled_draft_is_not_rewritten_as_pending(self):
        self.ledger["reviews"][0]["decision"]="APPROVED"
        packet=self.build()
        self.assertEqual(packet["summary"]["approved_total"],1)
        self.assertEqual(packet["summary"]["pending_total"],1)
        self.assertTrue(all(not item["scenario_enabled"] for item in packet["reviews"]))

if __name__ == "__main__":
    unittest.main()
