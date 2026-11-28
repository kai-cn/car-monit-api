import importlib.util
import os
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("scenario_probe", ROOT / "runner" / "scenario_probe.py")
probe = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(probe)


class ScenarioProbeTests(unittest.TestCase):
    def base(self, **updates):
        scenario = {"behavior_id":"HTTP-TEST-001","method":"GET","path":"/health",
                    "query":{},"headers":{},"body":None,"repeat":3}
        scenario.update(updates)
        return scenario

    def test_read_only_scenario_requires_three_samples(self):
        self.assertEqual(probe.validate_scenario(self.base(repeat=2)),
                         ["read-only scenarios require at least 3 repetitions for stability evidence"])

    def test_write_requires_explicit_repeat_safety(self):
        errors = probe.validate_scenario(self.base(method="POST", repeat=3))
        self.assertTrue(any("repeat_safe" in item for item in errors))

    def test_write_repeat_allowed_only_when_marked_safe(self):
        self.assertEqual(probe.validate_scenario(self.base(method="POST", repeat=3,
                                                           repeat_safe=True)), [])

    def test_environment_placeholder_is_expanded(self):
        os.environ["BEHAVIOR_SPEC_TEST_TOKEN"] = "synthetic-token"
        try:
            self.assertEqual(probe.expand_env("Bearer ${BEHAVIOR_SPEC_TEST_TOKEN}"),
                             "Bearer synthetic-token")
        finally:
            del os.environ["BEHAVIOR_SPEC_TEST_TOKEN"]

    def test_missing_environment_placeholder_fails_closed(self):
        with self.assertRaises(ValueError):
            probe.expand_env("${BEHAVIOR_SPEC_MISSING}")

    def test_fingerprint_does_not_expose_request_values(self):
        first = probe.request_fingerprint("GET", "/items", {"id":"secret-a"}, None)
        second = probe.request_fingerprint("GET", "/items", {"id":"secret-b"}, None)
        self.assertNotEqual(first, second)
        self.assertNotIn("secret-a", first)


if __name__ == "__main__":
    unittest.main()
