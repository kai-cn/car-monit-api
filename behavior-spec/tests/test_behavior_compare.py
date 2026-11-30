import importlib.util
import unittest
from pathlib import Path
import hashlib

MODULE_PATH = Path(__file__).parents[1] / "runner" / "behavior_compare.py"
SPEC = importlib.util.spec_from_file_location("behavior_compare", MODULE_PATH)
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


def scenario(**overrides):
    value = {
        "behavior_id": "TEST-001", "domain": "test", "title": "test",
        "description": "test", "method": "GET", "path": "/health", "risk": "low",
        "source": "FIXED_EXPECTATION", "assertions": {"status": 200, "body_mode": "json"},
        "comparison": {"mode": "semantic", "ignore_json_paths": []}, "enabled": True,
        "capture_body_preview": True,
        "oracle_record": {"behavior_id":"TEST-001","source":"FIXED_EXPECTATION",
                          "evidence":["behavior-spec/tests/test_behavior_compare.py"],
                          "fixture_id":"synthetic-health-v1","reviewer":"behavior-spec-test-suite",
                          "decision_id":"DEC-TEST-001","approved":True,
                          "approved_at":"2026-01-01T00:00:00Z"},
        "fixture_ref":"behavior-spec/fixtures/synthetic-health-v1.json",
    }
    value.update(overrides)
    if value.get("source") != "UNRESOLVED":
        value["oracle_record"] = {
            "behavior_id": value["behavior_id"], "source": value["source"],
            "evidence": ["unit-test synthetic fixture"], "fixture_id": "synthetic-health-v1",
            "reviewer": "unit-test", "decision_id": "DEC-TEST-001", "approved": True,
            "approved_at": "2026-01-01T00:00:00Z"
        }
    return value


def probe(body, status=200, stable=True, endpoint="/health", **extra):
    row = {"endpoint": endpoint, "method": "GET", "status": status,
           "bytes": len(body.encode()), "body": body, "stable": stable,
           "sha256_full": hashlib.sha256(body.encode()).hexdigest(),
           "body_truncated": False, "error": None,
           "stability_samples": [{"status": status, "sha256_full": hashlib.sha256(body.encode()).hexdigest(), "error": None} for _ in range(3)],
           "side_effects": []}
    row.update(extra)
    return {"variant": "test", "mode": "full", "endpoints": [row], "error": None}


class CatalogTests(unittest.TestCase):
    def test_duplicate_ids_rejected(self):
        cat = {"schema_version": "1.0.0", "catalog_id": "x",
               "scenarios": [scenario(), scenario()]}
        self.assertTrue(any("duplicate" in e for e in module.validate_catalog(cat)))

    def test_semantic_scenario_requires_explicit_body_preview_capture(self):
        s = scenario(capture_body_preview=False)
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[s]}
        self.assertTrue(any("capture_body_preview=true" in e for e in module.validate_catalog(cat)))

    def test_status_only_scenario_can_be_enabled_without_body_preview(self):
        s = scenario(source="FIXED_EXPECTATION", capture_body_preview=False,
                     assertions={"status":404,"body_mode":"observe"},
                     comparison={"mode":"status_only","ignore_json_paths":[]})
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[s]}
        self.assertEqual(module.validate_catalog(cat), [])

    def test_enabled_route_template_requires_path_params(self):
        s = scenario(path="/vehicles/{vehicleId}")
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[s]}
        self.assertTrue(any("path_params must exactly match" in e for e in module.validate_catalog(cat)))

    def test_enabled_route_template_accepts_env_path_param(self):
        s = scenario(path="/vehicles/{vehicleId}", path_params={"vehicleId":{"$env":"TEST_VEHICLE_ID"}})
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[s]}
        self.assertEqual(module.validate_catalog(cat), [])

    def test_enabled_observation_only_scenario_rejected(self):
        s = scenario(assertions={"status":None,"body_mode":"observe"},
                     comparison={"mode":"observe","ignore_json_paths":[]})
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[s]}
        self.assertTrue(any("observe-only" in e for e in module.validate_catalog(cat)))

    def test_unresolved_scenario_cannot_be_enabled(self):
        cat = {"schema_version": "1.0.0", "catalog_id": "x",
               "scenarios": [scenario(source="UNRESOLVED")]}
        self.assertTrue(any("UNRESOLVED" in e for e in module.validate_catalog(cat)))

    def test_disabled_requires_reason(self):
        cat = {"schema_version": "1.0.0", "catalog_id": "x",
               "scenarios": [scenario(enabled=False)]}
        self.assertTrue(any("disabled_reason" in e for e in module.validate_catalog(cat)))

    def test_enabled_scenario_requires_approved_oracle_fixture_and_decision(self):
        item = scenario()
        item.pop("oracle_record")
        item.pop("fixture_ref")
        catalog = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[item]}
        errors = module.validate_catalog(catalog)
        self.assertTrue(any("approved oracle_record" in error for error in errors))
        self.assertTrue(any("require fixture_ref" in error for error in errors))

    def test_unapproved_or_timezone_free_waiver_is_rejected(self):
        waiver = {"id":"W-1","reason":"reason","approved_by":"reviewer","approved":False,
                  "approved_at":"2026-01-01T00:00:00","expires_at":"2099-01-01T00:00:00Z"}
        cat = {"schema_version":"1.0.0","catalog_id":"x","scenarios":[scenario(waiver=waiver)]}
        errors = module.validate_catalog(cat)
        self.assertTrue(any("approved must be true" in e for e in errors))
        self.assertTrue(any("timezone" in e for e in errors))

    def test_exact_mode_cannot_ignore_fields(self):
        cat = {"schema_version": "1.0.0", "catalog_id": "x",
               "scenarios": [scenario(comparison={"mode":"exact","ignore_json_paths":["$.id"]})]}
        self.assertTrue(any("exact mode" in e for e in module.validate_catalog(cat)))


class ComparisonTests(unittest.TestCase):
    def catalog(self, **overrides):
        return {"scenarios": [scenario(**overrides)]}

    def compare(self, left, right, **overrides):
        return module.compare(self.catalog(**overrides), left, right)["results"][0]["verdict"]

    def test_exact_match(self):
        self.assertEqual(self.compare(probe('{"ok":true}'), probe('{"ok":true}')), "PASS_EXACT")

    def test_semantic_match_requires_explicit_path_rule(self):
        rule = {"mode":"semantic","ignore_json_paths":["$.requestId"]}
        report = module.compare({"scenarios":[scenario(comparison=rule)]},
                                probe('{"ok":true,"requestId":"a"}'),
                                probe('{"ok":true,"requestId":"b"}'))
        self.assertEqual(report["results"][0]["verdict"], "PASS_SEMANTIC", report["results"][0])

    def test_array_wildcard_normalization(self):
        rule = {"mode":"semantic","ignore_json_paths":["$.items[*].requestId"]}
        left = probe('{"items":[{"id":1,"requestId":"a"},{"id":2,"requestId":"b"}]}')
        right = probe('{"items":[{"id":1,"requestId":"x"},{"id":2,"requestId":"y"}]}')
        self.assertEqual(self.compare(left, right, comparison=rule), "PASS_SEMANTIC")

    def test_no_global_volatile_field_ignoring(self):
        self.assertEqual(self.compare(probe('{"timestamp":1}'), probe('{"timestamp":2}')), "DIFF_BODY")

    def test_expected_json_value_fails_even_when_both_implementations_match(self):
        s = scenario(assertions={"status":200,"body_mode":"json","json_equals":{"$.ok":True}})
        report = module.compare({"scenarios":[s]}, probe('{"ok":false}'), probe('{"ok":false}'))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_EXPECTATION")

    def test_expected_json_type_and_array_index(self):
        s = scenario(assertions={"status":200,"body_mode":"json",
                                 "json_types":{"$.items":"array","$.items[0].id":"integer"}})
        report = module.compare({"scenarios":[s]}, probe('{"items":[{"id":7}]}'),
                                probe('{"items":[{"id":7}]}'))
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

    def test_expected_response_headers_are_asserted(self):
        s = scenario(assertions={"status":200,"body_mode":"json",
                                 "headers":{"content-type":"application/json"}})
        left, right = probe('{"ok":true}'), probe('{"ok":true}')
        left["endpoints"][0]["headers"] = {"content-type":"application/json"}
        right["endpoints"][0]["headers"] = {"content-type":"text/plain"}
        report = module.compare({"scenarios":[s]}, left, right)
        self.assertEqual(report["results"][0]["verdict"], "DIFF_EXPECTATION")

    def test_side_effect_delta_must_match_and_be_present(self):
        s = scenario(assertions={"status":200,"body_mode":"json","side_effects":[
            {"system":"postgresql","scope":"test-ns","expected_delta":{"count":1}}
        ]})
        left, right = probe('{"ok":true}'), probe('{"ok":true}')
        evidence = {"system":"postgresql","scope":"test-ns","before":{"count":0},
                    "after":{"count":1},"delta":{"count":1}}
        left["endpoints"][0]["side_effects"] = [evidence]
        right["endpoints"][0]["side_effects"] = [evidence]
        self.assertEqual(module.compare({"scenarios":[s]}, left, right)["results"][0]["verdict"], "PASS_EXACT")
        right["endpoints"][0]["side_effects"] = []
        self.assertEqual(module.compare({"scenarios":[s]}, left, right)["results"][0]["verdict"], "MISSING_SIDE_EFFECT")
        right["endpoints"][0]["side_effects"] = [{**evidence,"delta":{"count":2}}]
        self.assertEqual(module.compare({"scenarios":[s]}, left, right)["results"][0]["verdict"], "DIFF_SIDE_EFFECT")
        left["endpoints"][0]["side_effects"] = [{**evidence,"delta":{"count":0}}]
        right["endpoints"][0]["side_effects"] = [evidence]
        self.assertEqual(module.compare({"scenarios":[s]}, left, right)["results"][0]["verdict"], "BASELINE_DEFECT")

    def test_probe_artifact_rejects_raw_side_effect_fields(self):
        bad = probe('{}')
        bad["endpoints"][0]["side_effects"] = [{
            "system":"postgresql","scope":"ns","before":{"count":0},
            "after":{"plateNo":"synthetic"},"delta":{"count":1}
        }]
        with self.assertRaisesRegex(ValueError, "forbidden raw field"):
            module.index_probe(bad, "test")

    def test_status_only_compares_status_without_storing_error_body(self):
        s = scenario(source="FIXED_EXPECTATION", capture_body_preview=False,
                     assertions={"status":404,"body_mode":"observe"},
                     comparison={"mode":"status_only","ignore_json_paths":[]})
        left, right = probe('{"error":"not found"}', status=404), probe('{"message":"missing"}', status=404)
        for row in (left["endpoints"][0], right["endpoints"][0]):
            row["body"] = ""
            row["body_truncated"] = True
        report = module.compare({"scenarios":[s]}, left, right)
        self.assertEqual(report["results"][0]["verdict"], "PASS_STATUS")

    def test_exact_mode_can_compare_hashes_without_storing_body_preview(self):
        s = scenario(comparison={"mode":"exact","ignore_json_paths":[]}, capture_body_preview=False)
        left, right = probe('{"sensitive":"synthetic"}'), probe('{"sensitive":"synthetic"}')
        for row in (left["endpoints"][0], right["endpoints"][0]):
            row["body"] = ""
            row["body_truncated"] = True
        report = module.compare({"scenarios":[s]}, left, right)
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

    def test_exact_mode_rejects_different_bytes(self):
        rule = {"mode":"exact","ignore_json_paths":[]}
        self.assertEqual(self.compare(probe('{"ok": true}'), probe('{"ok":true}'),
                                      comparison=rule), "DIFF_BODY")

    def test_status_mismatch(self):
        self.assertEqual(self.compare(probe('{}', 200), probe('{}', 500)), "DIFF_EXPECTATION")

    def test_baseline_defect_when_candidate_meets_product_oracle(self):
        self.assertEqual(self.compare(probe('{}', 500), probe('{}', 200)), "BASELINE_DEFECT")

    def test_baseline_body_defect_when_candidate_meets_json_oracle(self):
        s = scenario(assertions={"status":200,"body_mode":"json","json_equals":{"$.ok":True}})
        report = module.compare({"scenarios":[s]}, probe('{"ok":false}'), probe('{"ok":true}'))
        self.assertEqual(report["results"][0]["verdict"], "BASELINE_DEFECT")

    def test_baseline_status_defect_is_not_reported_when_candidate_body_also_violates_oracle(self):
        s = scenario(assertions={"status":200,"body_mode":"json","json_equals":{"$.ok":True}})
        report = module.compare({"scenarios":[s]}, probe('{"ok":false}', 500),
                                probe('{"ok":false}', 200))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_EXPECTATION")

    def test_missing_expected_header_is_invalid_environment(self):
        s = scenario(assertions={"status":200,"body_mode":"json","headers":{"content-type":"application/json"}})
        report = module.compare({"scenarios":[s]}, probe('{}'), probe('{}'))
        self.assertEqual(report["results"][0]["verdict"], "INVALID_ENV")

    def test_approved_unexpired_waiver_is_visible_but_non_blocking(self):
        waiver = {"id":"WAIVER-TEST-001","reason":"temporary upstream dependency",
                  "approved_by":"reviewer","approved":True,
                  "approved_at":"2026-01-01T00:00:00Z","expires_at":"2099-01-01T00:00:00Z"}
        report = module.compare({"scenarios":[scenario(waiver=waiver)]},
                                probe('{}', 200), probe('{}', 500))
        self.assertEqual(report["results"][0]["verdict"], "WAIVED")
        self.assertEqual(report["results"][0]["waived_verdict"], "DIFF_EXPECTATION")
        self.assertEqual(report["blocking_count"], 0)

    def test_expired_waiver_does_not_hide_failure(self):
        waiver = {"id":"WAIVER-TEST-002","reason":"expired",
                  "approved_by":"reviewer","approved":True,
                  "approved_at":"2000-01-01T00:00:00Z","expires_at":"2001-01-01T00:00:00Z"}
        report = module.compare({"scenarios":[scenario(waiver=waiver)]},
                                probe('{}', 200), probe('{}', 500))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_EXPECTATION")
        self.assertEqual(report["results"][0]["waiver_status"], "expired")
        self.assertEqual(report["blocking_count"], 1)

    def test_explicit_unsupported_variant_is_not_a_pass(self):
        candidate = probe('{}')
        candidate["variant"] = "rust"
        report = module.compare({"scenarios":[scenario(unsupported_variants=["rust"])]},
                                probe('{}'), candidate)
        self.assertEqual(report["results"][0]["verdict"], "UNSUPPORTED")

    def test_candidate_status_mismatch_without_expectation(self):
        self.assertEqual(self.compare(probe('{}', 200), probe('{}', 201),
                                      assertions={"status":None,"body_mode":"json"}), "DIFF_STATUS")

    def test_unstable_is_not_pass(self):
        self.assertEqual(self.compare(probe('{}', stable=False), probe('{}')), "NONDET")

    def test_missing_route(self):
        self.assertEqual(self.compare(probe('{}'), {"variant":"x","mode":"full","endpoints":[]}), "MISSING_ROUTE")

    def test_unresolved_is_not_pass(self):
        s = scenario(source="UNRESOLVED", enabled=False, disabled_reason="not approved")
        report = module.compare({"scenarios":[s]}, probe('{}'), probe('{}'))
        self.assertEqual(report["scenario_count"], 0)

    def test_route_template_matches_concrete_id(self):
        s = scenario(path="/vehicles/{vehicleId}")
        report = module.compare({"scenarios":[s]},
                                probe('{}', endpoint="/vehicles/abc-123"),
                                probe('{}', endpoint="/vehicles/abc-123"))
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

    def test_wrong_method_does_not_match(self):
        s = scenario(method="POST")
        self.assertEqual(self.compare(probe('{}'), probe('{}'), method="POST",
                                      assertions={"status":None,"body_mode":"json"}), "MISSING_ROUTE")

    def test_truncated_body_is_invalid_environment(self):
        left = probe('{"part":', body_truncated=True)
        right = probe('{"part":', body_truncated=True)
        self.assertEqual(self.compare(left, right,
                                      assertions={"status":None,"body_mode":"json"}), "INVALID_ENV")

    def test_json_body_contract_rejects_text_even_if_both_sides_match(self):
        self.assertEqual(self.compare(probe('not-json'), probe('not-json')), "DIFF_BODY")

    def test_reachability_artifact_is_not_comparable(self):
        left, right = probe('{}'), probe('{}')
        left["mode"] = right["mode"] = "reachability"
        self.assertEqual(self.compare(left, right), "INVALID_ENV")

    def test_less_than_three_samples_is_invalid(self):
        left, right = probe('{}'), probe('{}')
        left["endpoints"][0]["stability_samples"] = [{"status":200}]
        self.assertEqual(self.compare(left, right), "INVALID_ENV")

    def test_stability_samples_are_verified_not_just_trusted(self):
        left, right = probe('{}'), probe('{}')
        left["endpoints"][0]["stability_samples"][2]["sha256_full"] = "0" * 64
        self.assertEqual(self.compare(left, right), "NONDET")

    def test_missing_stability_flag_is_not_a_pass(self):
        left, right = probe('{}'), probe('{}')
        del left["endpoints"][0]["stable"]
        self.assertEqual(self.compare(left, right), "INVALID_ENV")

    def test_ambiguous_template_is_not_pass(self):
        s = scenario(path="/vehicles/{id}")
        left = {"variant":"x","mode":"full","endpoints":[
            probe('{}', endpoint="/vehicles/1")["endpoints"][0],
            probe('{}', endpoint="/vehicles/2")["endpoints"][0]]}
        self.assertEqual(module.compare({"scenarios":[s]}, left,
                         probe('{}', endpoint="/vehicles/3"))["results"][0]["verdict"], "AMBIGUOUS_ROUTE")


    def test_gaussdb_is_supported_as_distinct_side_effect_source(self):
        scenario_value = scenario(assertions={"status":200,"body_mode":"json","side_effects":[
            {"system":"gaussdb","scope":"synthetic-namespace","expected_delta":{"row_count":1}}
        ]})
        left, right = probe('{"ok":true}'), probe('{"ok":true}')
        evidence = {"system":"gaussdb","scope":"synthetic-namespace","before":{"row_count":0},
                    "after":{"row_count":1},"delta":{"row_count":1}}
        left["endpoints"][0]["side_effects"] = [evidence]
        right["endpoints"][0]["side_effects"] = [evidence]
        report = module.compare({"scenarios":[scenario_value]}, left, right)
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

    def test_negative_side_effect_delta_is_valid_and_compared(self):
        scenario_value = scenario(assertions={"status":200,"body_mode":"json","side_effects":[
            {"system":"gaussdb","scope":"synthetic-namespace","expected_delta":{"row_count":-1}}
        ]})
        left, right = probe('{"ok":true}'), probe('{"ok":true}')
        evidence = {"system":"gaussdb","scope":"synthetic-namespace",
                    "before":{"row_count":2,"digest":"a"*64},
                    "after":{"row_count":1,"digest":"b"*64},
                    "delta":{"row_count":-1,"before_digest":"a"*64,"after_digest":"b"*64}}
        left["endpoints"][0]["side_effects"] = [evidence]
        right["endpoints"][0]["side_effects"] = [evidence]
        report = module.compare({"scenarios":[scenario_value]}, left, right)
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

if __name__ == "__main__":
    unittest.main()
