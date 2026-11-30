#!/usr/bin/env python3
"""通过 GitHub API 核验真实矩阵证据对应的 PR 审批记录。"""
from __future__ import annotations

import argparse
import base64
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

import live_evidence
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

MANIFEST_PATH = "behavior-spec/evidence/accepted/live-matrix-manifest.json"
APPROVAL_PATH = "behavior-spec/evidence/accepted/live-matrix-approval.json"

REVIEW_URL = re.compile(
    r"^https://github\.com/(?P<owner>[A-Za-z0-9_.-]+)/(?P<repo>[A-Za-z0-9_.-]+)/"
    r"pull/(?P<number>[1-9][0-9]*)#pullrequestreview-(?P<review_id>[1-9][0-9]*)$"
)


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def _timestamp(value: Any) -> datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo is not None and parsed.utcoffset() is not None else None


def github_get(url: str, token: str | None) -> Any:
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "car-monit-api-live-evidence-review-verifier",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = Request(url, headers=headers, method="GET")
    try:
        with urlopen(request, timeout=15) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except (HTTPError, URLError, TimeoutError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"GitHub API request failed: {type(exc).__name__}") from None
    if not isinstance(payload, (dict, list)):
        raise ValueError("GitHub API returned an unsupported response")
    return payload


def verify_approval_review(
    manifest: Any,
    approval: Any,
    get_json: Callable[[str], Any],
    evidence_files: dict[str, Any] | None = None,
) -> dict[str, Any]:
    errors: list[str] = []
    if not isinstance(manifest, dict) or not isinstance(approval, dict):
        return {"schema_version": "1.0.0", "status": "INVALID", "errors": ["manifest and approval must be objects"]}
    workflow = manifest.get("workflow")
    repository = workflow.get("repository") if isinstance(workflow, dict) else None
    match = REVIEW_URL.fullmatch(approval.get("review_url", "")) if isinstance(approval.get("review_url"), str) else None
    if not match:
        return {"schema_version": "1.0.0", "status": "INVALID", "errors": ["approval.review_url must identify one exact GitHub pull-request review"]}
    review_repo = f"{match.group('owner')}/{match.group('repo')}"
    if review_repo.lower() != str(repository).lower():
        errors.append("review URL repository does not match evidence workflow repository")
        return {
            "schema_version": "1.0.0", "status": "INVALID",
            "repository": review_repo, "errors": errors,
        }
    pull_number = int(match.group("number"))
    review_id = int(match.group("review_id"))
    api_root = f"https://api.github.com/repos/{review_repo}"
    try:
        review = get_json(f"{api_root}/pulls/{pull_number}/reviews/{review_id}")
        reviews: list[dict[str, Any]] = []
        page = 1
        while page <= 100:
            page_reviews = get_json(
                f"{api_root}/pulls/{pull_number}/reviews?per_page=100&page={page}"
            )
            if not isinstance(page_reviews, list):
                raise ValueError("GitHub pull request review history is not an array")
            reviews.extend(item for item in page_reviews if isinstance(item, dict))
            if len(page_reviews) < 100:
                break
            page += 1
        else:
            raise ValueError("GitHub pull request review history exceeds the 100-page safety limit")
        pull = get_json(f"{api_root}/pulls/{pull_number}")
        repo_info = get_json(f"{api_root}")
        pull_files: list[dict[str, Any]] = []
        page = 1
        while page <= 100:
            page_files = get_json(
                f"{api_root}/pulls/{pull_number}/files?per_page=100&page={page}"
            )
            if not isinstance(page_files, list):
                raise ValueError("GitHub pull request changed-file list is not an array")
            pull_files.extend(item for item in page_files if isinstance(item, dict))
            if len(page_files) < 100:
                break
            page += 1
        else:
            raise ValueError("GitHub pull request changed-file list exceeds the 100-page safety limit")
    except (ValueError, OSError) as exc:
        return {
            "schema_version": "1.0.0", "status": "INVALID",
            "repository": review_repo, "pull_number": pull_number, "review_id": review_id,
            "errors": [str(exc)],
        }

    if pull.get("state") != "closed" or pull.get("merged") is not True:
        errors.append("evidence approval pull request must be closed and merged into the default branch")
    expected_paths = {MANIFEST_PATH, APPROVAL_PATH}
    if not isinstance(evidence_files, dict) or set(evidence_files) != expected_paths:
        errors.append("both accepted evidence files must be supplied for pull-request content verification")
    else:
        changed_paths = {
            item.get("filename") for item in pull_files
            if isinstance(item.get("filename"), str)
        }
        missing_paths = sorted(expected_paths - changed_paths)
        if missing_paths:
            errors.append("reviewed pull request does not change accepted evidence files: " + ", ".join(missing_paths))
        pull_head = (pull.get("head") or {}).get("sha")
        if not isinstance(pull_head, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", pull_head):
            errors.append("reviewed pull request head SHA is invalid")
        else:
            for path in sorted(expected_paths.intersection(changed_paths)):
                try:
                    content_record = get_json(f"{api_root}/contents/{path}?ref={pull_head}")
                    if (not isinstance(content_record, dict)
                            or content_record.get("type") != "file"
                            or content_record.get("encoding") != "base64"):
                        raise ValueError("GitHub contents API did not return a regular base64 file")
                    encoded = content_record.get("content")
                    if not isinstance(encoded, str):
                        raise ValueError("GitHub contents API file content is missing")
                    raw = base64.b64decode("".join(encoded.split()), validate=True)
                    actual_content = json.loads(raw.decode("utf-8"))
                    if actual_content != evidence_files[path]:
                        errors.append(f"reviewed pull request content does not match accepted file: {path}")
                except (ValueError, UnicodeError, json.JSONDecodeError) as exc:
                    errors.append(f"cannot verify reviewed evidence file {path}: {type(exc).__name__}")

    if review.get("id") != review_id:
        errors.append("GitHub review ID does not match review_url")
    if str(review.get("state", "")).upper() != "APPROVED":
        errors.append("referenced GitHub review is not APPROVED")
    actual_reviewer = (review.get("user") or {}).get("login")
    reviewer_association = str(review.get("author_association", "")).upper()
    if reviewer_association not in {"OWNER", "MEMBER", "COLLABORATOR"}:
        errors.append(
            "GitHub approval reviewer must have OWNER, MEMBER or COLLABORATOR association"
        )
    if not isinstance(reviews, list):
        errors.append("GitHub pull request review history is not an array")
    else:
        reviewer_history = [
            item for item in reviews
            if isinstance(item, dict) and (item.get("user") or {}).get("login") == actual_reviewer
        ]
        reviewer_history.sort(
            key=lambda item: _timestamp(item.get("submitted_at"))
            or datetime.min.replace(tzinfo=timezone.utc)
        )
        if not reviewer_history or reviewer_history[-1].get("id") != review_id:
            errors.append("referenced approval is not the latest submitted review by this reviewer")
        elif str(reviewer_history[-1].get("state", "")).upper() != "APPROVED":
            errors.append("latest review by the evidence approver is not APPROVED")
    if actual_reviewer != approval.get("reviewer"):
        errors.append("GitHub review author does not match approval.reviewer")
    pull_author = (pull.get("user") or {}).get("login")
    if actual_reviewer and actual_reviewer == pull_author:
        errors.append("evidence approver must not approve their own pull request")
    base = pull.get("base") or {}
    default_branch = repo_info.get("default_branch")
    if base.get("repo", {}).get("full_name", "").lower() != review_repo.lower():
        errors.append("reviewed pull request targets a different repository")
    if base.get("ref") != default_branch:
        errors.append("evidence approval pull request must target the repository default branch")
    if pull.get("state") not in {"open", "closed"}:
        errors.append("evidence approval pull request state is invalid")
    review_commit = review.get("commit_id")
    pull_head = (pull.get("head") or {}).get("sha")
    if not isinstance(review_commit, str) or review_commit != pull_head:
        errors.append("GitHub approval review is not attached to the current pull-request head commit")
    submitted = _timestamp(review.get("submitted_at"))
    declared = _timestamp(approval.get("approved_at"))
    if submitted is None or declared is None or submitted != declared:
        errors.append("approval.approved_at must exactly match GitHub review submitted_at")
    if approval.get("approved") is not True:
        errors.append("approval.approved must be true")
    if approval.get("evidence_sha256") != manifest.get("evidence_sha256"):
        errors.append("approval evidence digest does not match manifest")
    if approval.get("environment_id") != manifest.get("environment_id"):
        errors.append("approval environment does not match manifest")

    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.live-evidence-review-verification",
        "status": "VERIFIED" if not errors else "INVALID",
        "repository": review_repo,
        "pull_number": pull_number,
        "review_id": review_id,
        "reviewer": actual_reviewer,
        "reviewer_association": reviewer_association,
        "pull_request_author": pull_author,
        "base_branch": base.get("ref"),
        "default_branch": default_branch,
        "pull_request_state": pull.get("state"),
        "pull_request_merged": pull.get("merged") is True,
        "review_state": review.get("state"),
        "review_submitted_at": review.get("submitted_at"),
        "review_commit_sha": review_commit,
        "pull_request_head_sha": pull_head,
        "evidence_sha256": manifest.get("evidence_sha256"),
        "environment_id": manifest.get("environment_id"),
        "review_url": approval.get("review_url"),
        "errors": errors,
    }



def verify_live_workflow_run(
    manifest: Any, fetch_json: Callable[[str], dict[str, Any]]
) -> list[str]:
    """核验清单引用的隔离工作流确实在 master 上成功完成。"""
    if not isinstance(manifest, dict):
        return ["live evidence manifest must be a JSON object"]
    workflow = manifest.get("workflow")
    if not isinstance(workflow, dict):
        return ["live evidence manifest workflow metadata is missing"]
    run_id = workflow.get("run_id")
    attempt = workflow.get("run_attempt")
    if (not isinstance(run_id, int) or isinstance(run_id, bool) or run_id <= 0
            or not isinstance(attempt, int) or isinstance(attempt, bool) or attempt <= 0):
        return ["live evidence workflow run_id and run_attempt must be positive integers"]
    path = f"/repos/kai-cn/car-monit-api/actions/runs/{run_id}/attempts/{attempt}"
    try:
        run = fetch_json(path)
    except (OSError, ValueError, HTTPError, URLError) as exc:
        return [f"GitHub Actions run verification failed: {type(exc).__name__}"]
    if not isinstance(run, dict):
        return ["GitHub Actions run API response is invalid"]

    errors: list[str] = []
    if run.get("id") != run_id or run.get("run_attempt") != attempt:
        errors.append("GitHub Actions run ID or attempt does not match evidence manifest")
    if run.get("status") != "completed" or run.get("conclusion") != "success":
        errors.append("referenced GitHub Actions run must be completed successfully")
    if run.get("head_sha") != manifest.get("source_revision"):
        errors.append("GitHub Actions run head SHA does not match evidence source revision")
    if run.get("head_branch") != "master" or workflow.get("ref") != "refs/heads/master":
        errors.append("live evidence must originate from the master branch")
    if run.get("event") != "workflow_dispatch":
        errors.append("live evidence must originate from a manually dispatched isolated workflow")
    run_path = run.get("path")
    if (not isinstance(run_path, str)
            or not run_path.startswith(".github/workflows/behavior-spec-isolated.yml@")):
        errors.append("GitHub Actions run is not the isolated behavior-spec workflow")
    repository = run.get("repository")
    if not isinstance(repository, dict) or repository.get("full_name") != "kai-cn/car-monit-api":
        errors.append("GitHub Actions run repository does not match the benchmark repository")
    head_repository = run.get("head_repository")
    if not isinstance(head_repository, dict) or head_repository.get("full_name") != "kai-cn/car-monit-api":
        errors.append("GitHub Actions run head repository does not match the benchmark repository")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--approval", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--token-env", default="GITHUB_TOKEN")
    args = parser.parse_args()
    try:
        manifest = load_json(args.manifest)
        approval = load_json(args.approval)
        token = os.environ.get(args.token_env)
        if not token:
            raise ValueError(f"required GitHub API token environment variable is missing: {args.token_env}")
        manifest_errors = live_evidence.validate_evidence_manifest(manifest)
        if manifest_errors:
            raise ValueError("live evidence manifest invalid: " + "; ".join(manifest_errors))
        if Path(args.manifest).as_posix() != MANIFEST_PATH or Path(args.approval).as_posix() != APPROVAL_PATH:
            raise ValueError("manifest and approval must be the accepted evidence files under behavior-spec/evidence/accepted/")
        report = verify_approval_review(
            manifest, approval, lambda url: github_get(url, token),
            {MANIFEST_PATH: manifest, APPROVAL_PATH: approval}
        )
        workflow_errors = verify_live_workflow_run(
            manifest, lambda path: github_get("https://api.github.com" + path, token)
        )
        report["errors"].extend(workflow_errors)
        report["status"] = "VERIFIED" if not report["errors"] else "INVALID"
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(
            f"LIVE_EVIDENCE_REVIEW {report['status']} "
            f"repository={report.get('repository', 'unknown')} "
            f"pull={report.get('pull_number', 'unknown')} "
            f"review={report.get('review_id', 'unknown')}"
        )
        if report["errors"]:
            for error in report["errors"]:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        return 0
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
