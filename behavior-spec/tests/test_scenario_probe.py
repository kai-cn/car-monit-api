import importlib.util
import os
import unittest
from pathlib import Path
from unittest.mock import patch
import hashlib

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("scenario_probe", ROOT / "runner" / "scenario_probe.py")
probe = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(probe)


class FakeResponse:
    status = 200
    headers = {"content-type": "application/json"}
    def __init__(self, body):
        self.body = body
        self.closed = False
    def read(self, size=-1):
        if not self.body:
            return b""
        chunk, self.body = self.body[:size], self.body[size:]
        return chunk
    def close(self):
        self.closed = True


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

    def test_send_once_streams_full_hash_and_bounds_body_preview(self):
        body = b'{"payload":"123456789"}'
        fake = FakeResponse(body)
        with patch.object(probe, "open_no_redirect", return_value=fake):
            result = probe.send_once("http://127.0.0.1/health", "GET", {}, None, 2, 8,
                                     capture_body_preview=True)
        self.assertEqual(result["bytes"], len(body))
        self.assertEqual(result["sha256_full"], hashlib.sha256(body).hexdigest())
        self.assertTrue(result["body_truncated"])
        self.assertEqual(len(result["body"]), 8)
        self.assertTrue(fake.closed)

    def test_response_preview_is_not_captured_by_default(self):
        fake = FakeResponse(b'{"private":"synthetic"}')
        with patch.object(probe, "open_no_redirect", return_value=fake):
            result = probe.send_once("http://127.0.0.1/health", "GET", {}, None, 2, 64)
        self.assertEqual(result["body"], "")
        self.assertTrue(result["body_truncated"])
        self.assertEqual(result["bytes"], len(b'{"private":"synthetic"}'))

    def test_redirects_are_not_followed(self):
        handler = probe.NoRedirectHandler()
        request = __import__("urllib.request").request.Request("http://127.0.0.1/health")
        self.assertIsNone(handler.redirect_request(request, None, 302, "Found", {}, "https://evil.invalid/"))

    def test_path_parameter_values_are_not_written_to_artifact(self):
        secret = "private-vehicle-id/with-slash"
        os.environ["BEHAVIOR_SPEC_TEST_PATH_ID"] = secret
        captured = {}
        def fake_send(url, method, headers, body, timeout, body_limit, capture_body_preview=False):
            captured["url"] = url
            return {"status":200,"bytes":2,"sha256_full":hashlib.sha256(b"{}").hexdigest(),
                    "body":"{}","body_truncated":False,"error":None,"headers":{}}
        scenario = self.base(path="/vehicles/{vehicleId}",
                             path_params={"vehicleId":{"$env":"BEHAVIOR_SPEC_TEST_PATH_ID"}})
        try:
            with patch.object(probe, "send_once", side_effect=fake_send):
                result = probe.run_scenario(scenario, "http://127.0.0.1", "test")
        finally:
            del os.environ["BEHAVIOR_SPEC_TEST_PATH_ID"]
        encoded = __import__("json").dumps(result)
        self.assertIn("private-vehicle-id%2Fwith-slash", captured["url"])
        self.assertEqual(result["endpoints"][0]["endpoint"], "/vehicles/{vehicleId}")
        self.assertNotIn(secret, encoded)

    def test_path_params_must_match_template_placeholders(self):
        with self.assertRaisesRegex(ValueError, "exactly the placeholders"):
            probe.run_scenario(self.base(path="/vehicles/{id}", path_params={}),
                               "http://127.0.0.1", "test")

    def test_fingerprint_does_not_expose_request_values(self):
        first = probe.request_fingerprint("GET", "/items", {"id":"secret-a"}, None)
        second = probe.request_fingerprint("GET", "/items", {"id":"secret-b"}, None)
        self.assertNotEqual(first, second)
        self.assertNotIn("secret-a", first)


if __name__ == "__main__":
    unittest.main()
