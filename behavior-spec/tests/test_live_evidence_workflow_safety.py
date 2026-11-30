import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[2]


class LiveEvidenceWorkflowSafetyTests(unittest.TestCase):
    def setUp(self):
        self.offline = (ROOT / ".github" / "workflows" / "behavior-spec.yml").read_text(encoding="utf-8")
        self.isolated = (ROOT / ".github" / "workflows" / "behavior-spec-isolated.yml").read_text(encoding="utf-8")
        self.targets = json.loads(
            (ROOT / "behavior-spec" / "adapters" / "target-matrix.json").read_text(encoding="utf-8")
        )

    def test_online_evidence_verification_has_only_required_read_permissions(self):
        permissions = self.offline.split("permissions:", 1)[1].split("\njobs:", 1)[0]
        self.assertRegex(permissions, r"(?m)^\s+actions:\s+read$")
        self.assertRegex(permissions, r"(?m)^\s+contents:\s+read$")
        self.assertRegex(permissions, r"(?m)^\s+pull-requests:\s+read$")
        self.assertNotRegex(permissions, r"(?m)^\s+(actions|contents|pull-requests):\s+write$")

    def test_accepted_evidence_files_cannot_skip_online_review_and_run_verification(self):
        self.assertNotIn("Verify accepted live evidence approval through GitHub API", self.offline)
        audit_start = self.offline.index("      - name: Audit behavior benchmark release readiness")
        audit_end = self.offline.index("      - name: Run offline unit tests", audit_start)
        audit_step = self.offline[audit_start:audit_end]
        guard = 'if [[ "$GITHUB_REF" == "refs/heads/master" ]]; then'
        self.assertIn(guard, audit_step)
        self.assertLess(audit_step.index(guard), audit_step.index("verify_live_approval_review.py"))
        self.assertIn("GITHUB_TOKEN: " + "$" + "{{ github.token }}", audit_step)
        self.assertIn("--manifest \"$LIVE_MANIFEST\"", audit_step)
        self.assertIn("--approval \"$LIVE_APPROVAL\"", audit_step)
        self.assertIn("Deferring accepted live-evidence verification until the evidence PR is merged into master", audit_step)

    def test_live_evidence_workflow_is_manual_and_environment_gated(self):
        trigger = self.isolated.split("\njobs:", 1)[0]
        self.assertIn("workflow_dispatch:", trigger)
        self.assertNotRegex(trigger, r"(?m)^\s+(push|pull_request|schedule):")
        self.assertIn("environment: behavior-spec-isolated", self.isolated)
        self.assertIn("BEHAVIOR_SPEC_ENVIRONMENT_ID: " + "$" + "{{ vars.BEHAVIOR_SPEC_ENVIRONMENT_ID }}", self.isolated)
        self.assertIn("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON: " + "$" + "{{ secrets.BEHAVIOR_SPEC_COLLECTOR_ENV_JSON }}", self.isolated)
        self.assertIn("BEHAVIOR_SPEC_ALLOWED_HOSTS: " + "$" + "{{ vars.BEHAVIOR_SPEC_ALLOWED_HOSTS }}", self.isolated)

    def test_every_target_starts_disabled_and_read_only(self):
        self.assertEqual(len(self.targets["targets"]), 7)
        for target in self.targets["targets"]:
            with self.subTest(target=target["variant"]):
                self.assertIs(target["enabled"], False)
                self.assertIs(target["allow_write"], False)
                self.assertIs(target["allow_write_repeat"], False)
                self.assertIs(target["allow_response_preview"], False)
                self.assertIs(target["allow_remote"], False)
                self.assertTrue(target["base_url_env"].startswith("BEHAVIOR_SPEC_"))
                self.assertTrue(target["side_effect_manifest_dir"].startswith("behavior-spec/fixtures/collectors/"))

    def test_verifier_uses_fixed_github_api_host_and_repository(self):
        verifier = (ROOT / "behavior-spec" / "runner" / "verify_live_approval_review.py").read_text(encoding="utf-8")
        self.assertIn('"https://api.github.com" + path', verifier)
        self.assertIn('kai-cn/car-monit-api', verifier)
        self.assertNotIn("args.api_url", verifier)
        self.assertNotRegex(verifier, r"urlopen\(\s*review_url")

if __name__ == "__main__":
    unittest.main()
