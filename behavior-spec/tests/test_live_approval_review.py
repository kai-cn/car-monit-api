import base64
import importlib.util
import json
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
        self.evidence_files = {
            "behavior-spec/evidence/accepted/live-matrix-manifest.json": self.manifest,
            "behavior-spec/evidence/accepted/live-matrix-approval.json": self.approval
        }
        def encoded(value):
            return {
                "type":"file","encoding":"base64",
                "content":base64.b64encode(
                    json.dumps(value,ensure_ascii=False).encode("utf-8")
                ).decode("ascii")
            }
        self.responses = {
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123": {
                "id":123,"state":"APPROVED",
                "user":{"login":"maintainer-1"},
                "author_association":"COLLABORATOR",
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
            },
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/files?per_page=100&page=1": [
                {"filename":"behavior-spec/evidence/accepted/live-matrix-manifest.json"},
                {"filename":"behavior-spec/evidence/accepted/live-matrix-approval.json"}
            ],
            "https://api.github.com/repos/kai-cn/car-monit-api/contents/behavior-spec/evidence/accepted/live-matrix-manifest.json?ref="+"d"*40: encoded(self.manifest),
            "https://api.github.com/repos/kai-cn/car-monit-api/contents/behavior-spec/evidence/accepted/live-matrix-approval.json?ref="+"d"*40: encoded(self.approval)
        }

    def verify(self):
        return verifier.verify_approval_review(
            self.manifest,self.approval,lambda url:self.responses[url],self.evidence_files
        )

    def test_accepts_exact_approved_review_on_current_default_branch_pr(self):
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")
        self.assertEqual(report["review_id"],123)
        self.assertEqual(report["reviewer"],"maintainer-1")
        self.assertEqual(report["errors"],[])

    def test_rejects_approval_from_unassociated_github_user(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"
        ]["author_association"]="CONTRIBUTOR"
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("OWNER, MEMBER or COLLABORATOR" in item for item in report["errors"]))

    def test_rejects_missing_reviewer_association(self):
        del self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews/123"
        ]["author_association"]
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("OWNER, MEMBER or COLLABORATOR" in item for item in report["errors"]))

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
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/contents/behavior-spec/evidence/accepted/live-matrix-approval.json?ref="+"d"*40
        ]={
            "type":"file","encoding":"base64",
            "content":base64.b64encode(
                json.dumps(self.approval,ensure_ascii=False).encode("utf-8")
            ).decode("ascii")
        }
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")
        self.assertEqual(report["review_id"],123)

    def test_rejects_non_array_review_page(self):
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/reviews?per_page=100&page=1"]={"message":"rate limited"}
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("not an array" in item for item in report["errors"]))

    def test_rejects_approval_pr_that_did_not_change_both_accepted_evidence_files(self):
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/files?per_page=100&page=1"]=[
            {"filename":"behavior-spec/evidence/accepted/live-matrix-manifest.json"}
        ]
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("does not change accepted evidence files" in item for item in report["errors"]))

    def test_rejects_accepted_file_content_that_differs_from_reviewed_pr_head(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/contents/behavior-spec/evidence/accepted/live-matrix-manifest.json?ref="+"d"*40
        ]={
            "type":"file","encoding":"base64",
            "content":base64.b64encode(b'{"evidence_sha256":"tampered"}').decode("ascii")
        }
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("does not match accepted file" in item for item in report["errors"]))

    def test_rejects_open_pr_even_when_review_is_approved(self):
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"]["state"]="open"
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"]["merged"]=False
        report=self.verify()
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("must be closed and merged" in item for item in report["errors"]))

    def test_changed_evidence_files_are_paginated(self):
        first=[{"filename":f"docs/other-{i}.md"} for i in range(100)]
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/files?per_page=100&page=1"]=first
        self.responses["https://api.github.com/repos/kai-cn/car-monit-api/pulls/19/files?per_page=100&page=2"]=[
            {"filename":"behavior-spec/evidence/accepted/live-matrix-manifest.json"},
            {"filename":"behavior-spec/evidence/accepted/live-matrix-approval.json"}
        ]
        report=self.verify()
        self.assertEqual(report["status"],"VERIFIED")

    def test_rejects_closed_unmerged_pull_request(self):
        self.responses[
            "https://api.github.com/repos/kai-cn/car-monit-api/pulls/19"
        ]["merged"]=False
        report=self.verify()
        self.assertTrue(any("must be closed and merged" in item for item in report["errors"]))




class LiveApprovalWorkflowRunVerificationTests(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()
