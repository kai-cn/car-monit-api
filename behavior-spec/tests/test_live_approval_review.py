import importlib.util
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
sys.path.insert(0, str(RUNNER))
SPEC = importlib.util.spec_from_file_location(
    "verify_live_approval_review", RUNNER / "verify_live_approval_review.py"
)
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)


class LiveApprovalReviewVerificationTests(unittest.TestCase):
    def setUp(self):
        self.manifest = {
            "schema_version":"1.0.0",
            "evidence_sha256":"a"*64,
            "environment_id":"behavior-spec-isolated",
            "workflow":{"repository":"kai-cn/car-monit-api"}
        }
        self.approval = {
            "approved":True,
            "evidence_sha256":"a"*64,
            "environment_id":"behavior-spec-isolated",
            "reviewer":"maintainer-1",
            "approved_at":"2026-11-29T03:00:00+00:00",
            "review_url":"https://github.com/kai-cn/car-monit-api/pull/19#pullrequestreview-123"
        }
        self.responses = {
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123": {
                "id":123,"state":"APPROVED",
                "user":{"login":"maintainer-1"},
                "submitted_at":"2026-11-29T03:00:00Z",
                "commit_id":"d"*40
            },
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1": [{
                "id":123,"state":"APPROVED",
                "user":{"login":"maintainer-1"},
                "submitted_at":"2026-11-29T03:00:00Z",
                "commit_id":"d"*40
            }],
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19": {
                "state":"closed","merged":True,
                "user":{"login":"pull-author"},
                "base":{"ref":"master","repo":{"full_name":"kai-cn/car-monit-api"}},
                "head":{"sha":"d"*40}
            },
            "https://api.github.com/repos/kai-cn/car-monit-api": {
                "default_branch":"master"
            }
        }

    def verify(self):
        return verifier.verify_approval_review(
            self.manifest,self.approval,lambda url:self.responses[url]
        )

    def test_accepts_exact_approved_review_on_current_default_branch_pr(self):
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")
        self.assertEqual(report["review_id"],123)
        self.assertEqual(report["reviewer"],"maintainer-1")
        self.assertEqual(report["errors"],[])

    def test_rejects_review_not_attached_to_current_head(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"
        ]["commit_id"]="c"*40
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("current pull-request head" in item for item in report["errors"]))

    def test_rejects_superseded_approval_by_same_reviewer(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1"
        ].append({
            "id":124,"state":"CHANGES_REQUESTED",
            "user":{"login":"maintainer-1"},
            "submitted_at":"2026-11-29T03:01:00Z",
            "commit_id":"d"*40
        })
        report=self.verify()
        self.assertTrue(any("not the latest submitted review" in item for item in report["errors"]))

    def test_rejects_self_approval(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"
        ]["user"]["login"]="maintainer-1"
        report=self.verify()
        self.assertTrue(any("must not approve their own" in item for item in report["errors"]))

    def test_rejects_wrong_default_branch(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"
        ]["base"]["ref"]="develop"
        report=self.verify()
        self.assertTrue(any("default branch" in item for item in report["errors"]))

    def test_rejects_non_approved_review_and_reviewer_mismatch(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"
        ]["state"]="COMMENTED"
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"
        ]["user"]["login"]="another-reviewer"
        report=self.verify()
        self.assertTrue(any("not APPROVED" in item for item in report["errors"]))
        self.assertTrue(any("does not match approval.reviewer" in item for item in report["errors"]))

    def test_rejects_approval_timestamp_not_matching_github_review(self):
        self.approval["approved_at"]="2026-11-29T03:01:00+00:00"
        report=self.verify()
        self.assertTrue(any("exactly match GitHub review submitted_at" in item for item in report["errors"]))

    def test_rejects_review_url_for_another_repository(self):
        self.approval["review_url"]="https://github.com/other/repo/pull/19#pullrequestreview-123"
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("repository does not match" in item for item in report["errors"]))

    def test_review_history_pagination_finds_latest_reviewer_decision(self):
        first_page=[
            {
                "id":1000+i,"state":"COMMENTED",
                "user":{"login":f"reviewer-{i}"},
                "submitted_at":f"2026-11-29T02:{i%60:02d}:00Z",
                "commit_id":"d"*40
            }
            for i in range(100)
        ]
        second_page=[{
            "id":123,"state":"APPROVED",
            "user":{"login":"maintainer-1"},
            "submitted_at":"2026-11-29T03:00:00Z",
            "commit_id":"d"*40
        }]
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1"]=first_page
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=2"]=second_page
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")
        self.assertEqual(report["review_id"],123)

    def test_reviewer_history_is_sorted_by_instant_not_timestamp_text(self):
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1"]=[
            {
                "id":124,"state":"CHANGES_REQUESTED",
                "user":{"login":"maintainer-1"},
                "submitted_at":"2026-11-29T03:00:00+02:00",
                "commit_id":"d"*40
            },
            {
                "id":123,"state":"APPROVED",
                "user":{"login":"maintainer-1"},
                "submitted_at":"2026-11-29T02:00:00+00:00",
                "commit_id":"d"*40
            }
        ]
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"]["submitted_at"]="2026-11-29T02:00:00Z"
        self.approval["approved_at"]="2026-11-29T02:00:00+00:00"
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")
        self.assertEqual(report["review_id"],123)

    def test_rejects_non_array_review_page(self):
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1"]={"message":"rate limited"}
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("not an array" in item for item in report["errors"]))

    def test_rejects_closed_unmerged_pull_request(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"
        ]["merged"]=False
        report=self.verify()
        self.assertTrue(any("closed without merging" in item for item in report["errors"]))


if __name__ == "__main__":
    unittest.main()
