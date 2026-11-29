import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "runner"))
import verify_live_approval_review as verifier


class LiveApprovalReviewVerificationTests(unittest.TestCase):
    def setUp(self):
        self.approval = {
            "schema_version":"1.0.0",
            "approved":True,
            "evidence_sha256":"a"*64,
            "environment_id":"isolated-ci-01",
            "reviewer":"maintainer",
            "decision_id":"DEC-LIVE-2026-001",
            "approved_at":"2026-11-29T12:00:00+00:00",
            "review_url":"https://github.com/kai-cn/car-monit-api/pull/42#pullrequestreview-123"
        }
        self.review = {
            "id":123,
            "state":"APPROVED",
            "user":{"login":"maintainer"},
            "commit_id":"b"*40,
            "submitted_at":"2026-11-29T11:00:00Z",
            "html_url":self.approval["review_url"]
        }
        self.pull = {
            "state":"closed",
            "merged_at":"2026-11-29T11:30:00Z",
            "user":{"login":"contributor"},
            "head":{"sha":"b"*40}
        }

    def fetcher(self, review=None, pull=None):
        values = {
            "/repos/kai-cn/car-monit-api/pulls/42/reviews/123":review or self.review,
            "/repos/kai-cn/car-monit-api/pulls/42":pull or self.pull
        }
        calls=[]
        def fetch(path):
            calls.append(path)
            return values[path]
        return fetch,calls

    def test_approved_independent_review_on_merged_current_head_is_accepted(self):
        fetch,calls=self.fetcher()
        self.assertEqual(verifier.verify_live_approval_review(self.approval,fetch),[])
        self.assertEqual(len(calls),2)

    def test_unapproved_review_is_rejected(self):
        review=dict(self.review,state="CHANGES_REQUESTED")
        fetch,_=self.fetcher(review=review)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("not APPROVED" in item for item in errors))

    def test_review_author_must_match_approval_reviewer(self):
        review=dict(self.review,user={"login":"different-maintainer"})
        fetch,_=self.fetcher(review=review)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("does not match approval.reviewer" in item for item in errors))

    def test_pull_request_author_cannot_approve_own_evidence(self):
        pull=dict(self.pull,user={"login":"maintainer"})
        fetch,_=self.fetcher(pull=pull)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("other than the pull request author" in item for item in errors))

    def test_unmerged_review_pr_is_rejected(self):
        pull=dict(self.pull,merged_at=None,state="open")
        fetch,_=self.fetcher(pull=pull)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("must be merged" in item for item in errors))

    def test_review_of_old_head_is_rejected(self):
        pull=dict(self.pull,head={"sha":"c"*40})
        fetch,_=self.fetcher(pull=pull)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("current pull request head" in item for item in errors))

    def test_review_must_precede_approval_timestamp(self):
        approval=dict(self.approval,approved_at="2026-11-29T10:00:00+00:00")
        fetch,_=self.fetcher()
        errors=verifier.verify_live_approval_review(approval,fetch)
        self.assertTrue(any("predates" in item for item in errors))

    def workflow_manifest(self):
        return {
            "source_revision":"d"*40,
            "workflow":{
                "repository":"kai-cn/car-monit-api",
                "ref":"refs/heads/master",
                "commit_sha":"d"*40,
                "run_id":456,
                "run_attempt":2
            }
        }

    def workflow_run(self):
        return {
            "id":456,"run_attempt":2,
            "status":"completed","conclusion":"success",
            "head_sha":"d"*40,"head_branch":"master",
            "event":"workflow_dispatch",
            "path":".github/workflows/behavior-spec-isolated.yml@refs/heads/master",
            "repository":{"full_name":"kai-cn/car-monit-api"},
            "head_repository":{"full_name":"kai-cn/car-monit-api"}
        }

    def test_successful_master_isolated_workflow_run_is_accepted(self):
        manifest=self.workflow_manifest()
        run=self.workflow_run()
        def fetch(path):
            self.assertEqual(path,"/repos/kai-cn/car-monit-api/actions/runs/456/attempts/2")
            return run
        self.assertEqual(verifier.verify_live_workflow_run(manifest,fetch),[])

    def test_failed_or_incomplete_workflow_run_is_rejected(self):
        manifest=self.workflow_manifest()
        run=dict(self.workflow_run(),conclusion="failure")
        errors=verifier.verify_live_workflow_run(manifest,lambda _:run)
        self.assertTrue(any("completed successfully" in item for item in errors))

    def test_workflow_run_revision_must_match_manifest(self):
        manifest=self.workflow_manifest()
        run=dict(self.workflow_run(),head_sha="e"*40)
        errors=verifier.verify_live_workflow_run(manifest,lambda _:run)
        self.assertTrue(any("source revision" in item for item in errors))

    def test_only_manual_isolated_workflow_on_master_is_accepted(self):
        manifest=self.workflow_manifest()
        run=dict(self.workflow_run(),event="push")
        errors=verifier.verify_live_workflow_run(manifest,lambda _:run)
        self.assertTrue(any("manually dispatched" in item for item in errors))
        run=dict(self.workflow_run(),path=".github/workflows/behavior-spec.yml@refs/heads/master")
        errors=verifier.verify_live_workflow_run(manifest,lambda _:run)
        self.assertTrue(any("isolated behavior-spec workflow" in item for item in errors))

    def test_workflow_run_repository_must_match(self):
        manifest=self.workflow_manifest()
        run=dict(self.workflow_run(),repository={"full_name":"attacker/fork"})
        errors=verifier.verify_live_workflow_run(manifest,lambda _:run)
        self.assertTrue(any("repository does not match" in item for item in errors))

    def test_review_url_must_be_exact_repository_review_anchor(self):
        approval=dict(self.approval,review_url="https://evil.example/kai-cn/car-monit-api/pull/42#pullrequestreview-123")
        def unexpected(_):
            raise AssertionError("API must not be called for an invalid URL")
        errors=verifier.verify_live_approval_review(approval,unexpected)
        self.assertTrue(any("exact review URL" in item for item in errors))

    def test_review_id_and_canonical_url_must_match(self):
        review=dict(self.review,id=124)
        fetch,_=self.fetcher(review=review)
        errors=verifier.verify_live_approval_review(self.approval,fetch)
        self.assertTrue(any("review ID" in item for item in errors))

if __name__ == "__main__":
    unittest.main()
