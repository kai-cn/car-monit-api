#!/usr/bin/env python3
"""通过 GitHub API 在线验证真实矩阵证据所引用的独立 PR 审批。"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import live_evidence

REVIEW_URL = re.compile(
    r"^https://github\.com/kai-cn/car-monit-api/pull/([1-9][0-9]*)"
    r"#pullrequestreview-([1-9][0-9]*)$"
)


def _parse_timestamp(value: Any) -> datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        return None
    return parsed


def verify_live_approval_review(
    approval: Any, fetch_json: Callable[[str], dict[str, Any]]
) -> list[str]:
    """验证引用的 Review 确实存在、已批准、未过期且由独立审核人提交。"""
    if not isinstance(approval, dict):
        return ["live evidence approval must be a JSON object"]
    review_url = approval.get("review_url")
    match = REVIEW_URL.fullmatch(review_url) if isinstance(review_url, str) else None
    if not match:
        return ["approval.review_url must be an exact review URL in kai-cn/car-monit-api"]

    pull_number, review_id = (int(value) for value in match.groups())
    review_path = f"/repos/kai-cn/car-monit-api/pulls/{pull_number}/reviews/{review_id}"
    pull_path = f"/repos/kai-cn/car-monit-api/pulls/{pull_number}"
    try:
        review = fetch_json(review_path)
        pull = fetch_json(pull_path)
    except (OSError, ValueError, HTTPError, URLError) as exc:
        return [f"GitHub review verification failed: {type(exc).__name__}"]

    errors: list[str] = []
    if not isinstance(review, dict) or not isinstance(pull, dict):
        return ["GitHub review or pull request API response is invalid"]
    if review.get("id") != review_id:
        errors.append("GitHub review ID does not match review_url")
    if review.get("state") != "APPROVED":
        errors.append("referenced GitHub review is not APPROVED")

    reviewer = review.get("user", {}).get("login") if isinstance(review.get("user"), dict) else None
    if reviewer != approval.get("reviewer"):
        errors.append("GitHub review author does not match approval.reviewer")
    pull_author = pull.get("user", {}).get("login") if isinstance(pull.get("user"), dict) else None
    if not isinstance(reviewer, str) or not isinstance(pull_author, str):
        errors.append("GitHub review author or pull request author is missing")
    elif reviewer.casefold() == pull_author.casefold():
        errors.append("evidence approval must be submitted by someone other than the pull request author")

    if pull.get("state") != "closed" or not pull.get("merged_at"):
        errors.append("evidence approval pull request must be merged")
    head = pull.get("head")
    head_sha = head.get("sha") if isinstance(head, dict) else None
    if not isinstance(head_sha, str) or review.get("commit_id") != head_sha:
        errors.append("GitHub review does not approve the current pull request head commit")

    expected_review_url = f"https://github.com/kai-cn/car-monit-api/pull/{pull_number}#pullrequestreview-{review_id}"
    if review.get("html_url") != expected_review_url:
        errors.append("GitHub review canonical URL does not match approval.review_url")

    submitted_at = _parse_timestamp(review.get("submitted_at"))
    approved_at = _parse_timestamp(approval.get("approved_at"))
    if submitted_at is None:
        errors.append("GitHub review submitted_at is missing or has no timezone")
    if approved_at is None:
        errors.append("approval.approved_at must be an ISO-8601 timestamp with timezone")
    elif submitted_at is not None and approved_at < submitted_at:
        errors.append("approval.approved_at predates the GitHub review submission")
    return errors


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


def github_api_fetcher(token: str) -> Callable[[str], dict[str, Any]]:
    """创建仅访问固定 GitHub API 主机的只读请求函数。"""
    def fetch_json(path: str) -> dict[str, Any]:
        if not (path.startswith("/repos/kai-cn/car-monit-api/pulls/")
                or path.startswith("/repos/kai-cn/car-monit-api/actions/runs/")):
            raise ValueError("unsupported GitHub API path")
        request = Request(
            "https://api.github.com" + path,
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {token}",
                "X-GitHub-Api-Version": "2022-11-28",
                "User-Agent": "car-monit-api-live-evidence-verifier",
            },
        )
        with urlopen(request, timeout=15) as response:
            payload = json.loads(response.read().decode("utf-8"))
        if not isinstance(payload, dict):
            raise ValueError("GitHub API returned a non-object response")
        return payload
    return fetch_json


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--approval", required=True)
    parser.add_argument("--token-env", default="GITHUB_TOKEN")
    args = parser.parse_args()
    try:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
        approval = json.loads(Path(args.approval).read_text(encoding="utf-8"))
        manifest_errors = live_evidence.validate_evidence_manifest(manifest)
        if manifest_errors:
            raise ValueError("live evidence manifest invalid: " + "; ".join(manifest_errors))
        token = os.environ.get(args.token_env)
        if not token:
            raise ValueError(f"required GitHub API token environment variable is missing: {args.token_env}")
        fetch_json = github_api_fetcher(token)
        errors = verify_live_approval_review(approval, fetch_json)
        errors.extend(verify_live_workflow_run(manifest, fetch_json))
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        print("LIVE_EVIDENCE_GITHUB_REVIEW_OK reviewer=" + approval["reviewer"] +
              " workflow_run=" + str(manifest["workflow"]["run_id"]))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
