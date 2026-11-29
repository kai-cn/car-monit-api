import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("merge_side_effects", ROOT / "runner" / "merge_side_effects.py")
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


def snapshot(**overrides):
    item = {"behavior_id":"SYNC-TEST-001","system":"postgresql","scope":"isolated-test",
            "before":{"count":0},"after":{"count":1},"delta":{"count":1}}
    item.update(overrides)
    return {"schema_version":"1.0.0","side_effects":[item]}


def artifact():
    return {"schema_version":"1.0.0","variant":"go","mode":"full",
            "endpoints":[{"behavior_id":"SYNC-TEST-001","method":"POST","endpoint":"/sync",
                          "status":200,"bytes":2,"sha256_full":"0"*64,"body":"{}",
                          "body_truncated":False,"stable":True,"stability_samples":[]} ]}


class SideEffectMergeTests(unittest.TestCase):
    def test_merges_aggregate_evidence_by_behavior_id(self):
        result = module.merge(artifact(), snapshot())
        row = result["endpoints"][0]
        self.assertEqual(row["side_effects"][0]["delta"], {"count":1})

    def test_rejects_unknown_behavior_id(self):
        with self.assertRaisesRegex(ValueError, "unknown behavior_id"):
            module.merge(artifact(), snapshot(behavior_id="UNKNOWN-001"))

    def test_rejects_duplicate_evidence(self):
        data = snapshot()
        data["side_effects"].append(dict(data["side_effects"][0]))
        with self.assertRaisesRegex(ValueError, "duplicate"):
            module.merge(artifact(), data)

    def test_rejects_raw_business_keys(self):
        data = snapshot()
        data["side_effects"][0]["after"]["plateNo"] = "synthetic-plate"
        with self.assertRaisesRegex(ValueError, "forbidden"):
            module.merge(artifact(), data)

    def test_rejects_raw_arrays_and_nested_records(self):
        data = snapshot()
        data["side_effects"][0]["after"]["records"] = [{"id":1}]
        with self.assertRaisesRegex(ValueError, "forbidden"):
            module.merge(artifact(), data)


    def test_accepts_gaussdb_snapshot(self):
        data = snapshot(system="gaussdb")
        result = module.merge(artifact(), data)
        self.assertEqual(result["endpoints"][0]["side_effects"][0]["system"], "gaussdb")

    def test_signed_counter_delta_and_state_digests_are_valid(self):
        data = snapshot()
        item = data["side_effects"][0]
        item["before"] = {"row_count": 2, "digest": "a" * 64}
        item["after"] = {"row_count": 1, "digest": "b" * 64}
        item["delta"] = {"row_count": -1, "before_digest": "a" * 64, "after_digest": "b" * 64}
        result = module.merge(artifact(), data)
        self.assertEqual(result["endpoints"][0]["side_effects"][0]["delta"]["row_count"], -1)

if __name__ == "__main__":
    unittest.main()
