#!/usr/bin/env python3
"""校验真实矩阵证据清单及其独立审批记录。"""
from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime
from pathlib import Path
from typing import Any

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
REVISION_RE = re.compile(r"^[0-9a-f]{40}$")
IDENTITY_SCHEMA_PATH = Path(__file__).resolve().parents[2] / "behavior-spec" / "schemas" / "deployment-identity.schema.json"
IDENTITY_SCHEMA = json.loads(IDENTITY_SCHEMA_PATH.read_text(encoding="utf-8"))
IDENTITY_VARIANTS = tuple(IDENTITY_SCHEMA["properties"]["variant"]["enum"])
VARIANT_RE = re.compile(r"^[a-z][a-z0-9_-]{0,31}$")
BUILD_REF_RE = re.compile(
    "^(?:" + "|".join(
        pattern["pattern"][1:-1]
        for pattern in IDENTITY_SCHEMA["properties"]["build_ref"]["oneOf"]
    ) + ")$"
)
ENVIRONMENT_RE = re.compile(IDENTITY_SCHEMA["properties"]["environment_id"]["pattern"])
GITHUB_LOGIN_RE = re.compile(r"^[A-Za-z0-9-]{1,39}$")
DECISION_RE = re.compile(r"^DEC-[A-Z0-9][A-Z0-9-]{2,63}$")


def canonical_sha256(value: dict[str, Any]) -> str:
    """对去除 evidence_sha256 后的规范 JSON 计算摘要。"""
    payload = {key: item for key, item in value.items() if key != "evidence_sha256"}
    encoded = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def _aware_timestamp(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return parsed.tzinfo is not None and parsed.utcoffset() is not None


def validate_evidence_manifest(manifest: Any) -> list[str]:
    """验证证据清单结构、工作流来源、矩阵完整性和清单自身摘要。"""
    errors: list[str] = []
    if not isinstance(manifest, dict):
        return ["live evidence manifest must be a JSON object"]
    if manifest.get("schema_version") != "1.0.0":
        errors.append("live evidence manifest schema_version must be 1.0.0")
    if manifest.get("status") != "PENDING_REVIEW":
        errors.append("live evidence manifest status must remain PENDING_REVIEW")
    digest = manifest.get("evidence_sha256")
    if not isinstance(digest, str) or not SHA256_RE.fullmatch(digest):
        errors.append("evidence_sha256 must be a lowercase 64-character SHA-256")
    elif canonical_sha256(manifest) != digest:
        errors.append("evidence_sha256 does not match the canonical evidence manifest")

    if not isinstance(manifest.get("source_revision"), str) or not REVISION_RE.fullmatch(manifest["source_revision"]):
        errors.append("source_revision must be a full 40-character commit SHA")
    if not isinstance(manifest.get("environment_id"), str) or not ENVIRONMENT_RE.fullmatch(manifest["environment_id"]):
        errors.append("environment_id is missing or invalid")
    if not isinstance(manifest.get("approved_catalog_sha256"), str) or not SHA256_RE.fullmatch(manifest["approved_catalog_sha256"]):
        errors.append("approved_catalog_sha256 must be a lowercase 64-character SHA-256")
    behavior_ids = manifest.get("enabled_behavior_ids")
    if (not isinstance(behavior_ids, list)
            or any(not isinstance(item, str) or not re.fullmatch(r"[A-Z][A-Z0-9-]+", item) for item in behavior_ids)):
        errors.append("enabled_behavior_ids must be an array of valid behavior IDs")
        behavior_ids = []
    if len(behavior_ids) != len(set(behavior_ids)):
        errors.append("enabled_behavior_ids must not contain duplicates")
    if not _aware_timestamp(manifest.get("created_at")):
        errors.append("created_at must be an ISO-8601 timestamp with timezone")

    workflow = manifest.get("workflow")
    if not isinstance(workflow, dict):
        errors.append("workflow metadata is required")
    else:
        if workflow.get("repository") != "kai-cn/car-monit-api":
            errors.append("workflow.repository must be kai-cn/car-monit-api")
        if workflow.get("ref") != "refs/heads/master":
            errors.append("live evidence must originate from refs/heads/master")
        if workflow.get("commit_sha") != manifest.get("source_revision"):
            errors.append("workflow.commit_sha must equal source_revision")
        for field in ("run_id", "run_attempt"):
            value = workflow.get(field)
            if not isinstance(value, int) or isinstance(value, bool) or value <= 0:
                errors.append(f"workflow.{field} must be a positive integer")

    preflight = manifest.get("preflight")
    if not isinstance(preflight, dict):
        errors.append("preflight binding metadata is required")
        preflight = {}
    for field in ("report_sha256", "catalog_sha256", "target_matrix_sha256", "target_matrix_file_sha256", "environment_id_sha256"):
        if not isinstance(preflight.get(field), str) or not SHA256_RE.fullmatch(preflight[field]):
            errors.append(f"preflight.{field} must be a lowercase 64-character SHA-256")
    if preflight.get("catalog_sha256") != manifest.get("approved_catalog_sha256"):
        errors.append("preflight.catalog_sha256 must match approved_catalog_sha256")
    if preflight.get("environment_id_sha256") != hashlib.sha256(
            str(manifest.get("environment_id", "")).encode("utf-8")).hexdigest():
        errors.append("preflight.environment_id_sha256 does not match evidence environment")
    if preflight.get("source_revision") != manifest.get("source_revision"):
        errors.append("preflight.source_revision must match evidence source_revision")
    if not isinstance(preflight.get("workflow_run_id"), int) or isinstance(preflight.get("workflow_run_id"), bool):
        errors.append("preflight.workflow_run_id must be an integer")
    if not isinstance(preflight.get("workflow_run_attempt"), int) or isinstance(preflight.get("workflow_run_attempt"), bool):
        errors.append("preflight.workflow_run_attempt must be an integer")
    workflow_binding = manifest.get("workflow")
    if isinstance(workflow_binding, dict):
        if preflight.get("workflow_run_id") != workflow_binding.get("run_id"):
            errors.append("preflight.workflow_run_id does not match workflow.run_id")
        if preflight.get("workflow_run_attempt") != workflow_binding.get("run_attempt"):
            errors.append("preflight.workflow_run_attempt does not match workflow.run_attempt")

    matrix = manifest.get("matrix")
    if not isinstance(matrix, dict):
        errors.append("matrix summary is required")
        matrix = {}
    for field in ("scenario_count", "target_count", "pair_count", "blocking_count", "completed_matrix_runs"):
        value = matrix.get(field)
        if not isinstance(value, int) or isinstance(value, bool) or value < 0:
            errors.append(f"matrix.{field} must be a non-negative integer")
    scenario_count = matrix.get("scenario_count", 0)
    target_count = matrix.get("target_count", 0)
    if isinstance(scenario_count, int) and scenario_count < 1:
        errors.append("matrix.scenario_count must be positive")
    if isinstance(scenario_count, int) and not isinstance(scenario_count, bool) and len(behavior_ids) != scenario_count:
        errors.append("enabled_behavior_ids length must equal matrix.scenario_count")
    if isinstance(target_count, int) and target_count < 2:
        errors.append("matrix.target_count must be at least two")
    if matrix.get("completed_matrix_runs") != 1:
        errors.append("matrix.completed_matrix_runs must equal one verified matrix execution")
    if matrix.get("blocking_count") != 0:
        errors.append("matrix.blocking_count must be zero")
    if (isinstance(target_count, int) and not isinstance(target_count, bool)
            and matrix.get("pair_count") != target_count * (target_count - 1)):
        errors.append("matrix.pair_count must cover every directed target pair")

    variants = matrix.get("variants")
    if not isinstance(variants, list) or any(not isinstance(item, str) or not VARIANT_RE.fullmatch(item) for item in variants):
        errors.append("matrix.variants must be an array of valid target names")
        variants = []
    if len(variants) != len(set(variants)):
        errors.append("matrix.variants must not contain duplicates")
    if isinstance(target_count, int) and not isinstance(target_count, bool) and len(variants) != target_count:
        errors.append("matrix.variants length must equal target_count")

    files = manifest.get("files")
    if not isinstance(files, list):
        errors.append("files must be an array")
        files = []
    paths: set[str] = set()
    file_variants: list[str] = []
    roles: list[str] = []
    for index, item in enumerate(files):
        where = f"files[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{where} must be an object")
            continue
        name = item.get("name")
        if not isinstance(name, str) or name != name.rsplit("/", 1)[-1] or name in {"", ".", ".."}:
            errors.append(f"{where}.name must be a simple file name")
        relative_path = item.get("relative_path")
        if (not isinstance(relative_path, str) or relative_path.startswith("/")
                or "\\" in relative_path or ".." in relative_path.split("/")
                or relative_path in {"", "."}):
            errors.append(f"{where}.relative_path must be a safe relative artifact path")
        elif relative_path in paths:
            errors.append(f"duplicate evidence artifact path: {relative_path}")
        else:
            paths.add(relative_path)
            if isinstance(name, str) and name != relative_path.rsplit("/", 1)[-1]:
                errors.append(f"{where}.name must match the relative_path basename")
        role = item.get("role")
        roles.append(role if isinstance(role, str) else "")
        expected_path = {
            "matrix_run": "matrix-run.json",
            "matrix_report": "matrix-report.json",
            "probe_summary": "probes/matrix-summary.json",
            "preflight_report": "isolated-preflight-report.json",
            "target_matrix": "target-matrix.json",
        }.get(role)
        if expected_path and relative_path != expected_path:
            errors.append(f"{where}.relative_path must equal {expected_path}")
        if role == "target_probe" and isinstance(item.get("variant"), str):
            if relative_path != f"probes/{item['variant']}.json":
                errors.append(f"{where}.relative_path must match the target probe path")
        digest_value = item.get("sha256")
        if not isinstance(digest_value, str) or not SHA256_RE.fullmatch(digest_value):
            errors.append(f"{where}.sha256 must be a lowercase 64-character SHA-256")
        size = item.get("size_bytes")
        if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
            errors.append(f"{where}.size_bytes must be a positive integer")
        if role == "target_probe":
            variant = item.get("variant")
            if (not isinstance(variant, str) or not VARIANT_RE.fullmatch(variant)
                    or variant not in IDENTITY_VARIANTS):
                errors.append(f"{where}.variant is invalid or not declared in the deployment identity schema")
            else:
                file_variants.append(variant)
                if name != f"{variant}.json":
                    errors.append(f"{where}.name must match the target variant")
            if item.get("environment_id") != manifest.get("environment_id"):
                errors.append(f"{where}.environment_id does not match the evidence environment")
            if not isinstance(item.get("build_ref"), str) or not BUILD_REF_RE.fullmatch(item.get("build_ref", "")):
                errors.append(f"{where}.build_ref must be a full Git commit SHA or SHA-256 digest")
            if not isinstance(item.get("identity_sha256"), str) or not SHA256_RE.fullmatch(item.get("identity_sha256", "")):
                errors.append(f"{where}.identity_sha256 must bind the runtime deployment identity")
            if item.get("endpoint_count") != scenario_count:
                errors.append(f"{where}.endpoint_count must equal matrix.scenario_count")
    if (roles.count("matrix_run") != 1 or roles.count("matrix_report") != 1
            or roles.count("probe_summary") != 1 or roles.count("preflight_report") != 1
            or roles.count("target_matrix") != 1):
        errors.append("files must contain exactly one matrix_run, matrix_report, probe_summary, preflight_report and target_matrix record")
    preflight_files = [item for item in files if isinstance(item, dict) and item.get("role") == "preflight_report"]
    if len(preflight_files) == 1 and preflight.get("report_sha256") != preflight_files[0].get("sha256"):
        errors.append("preflight.report_sha256 does not match the preflight report artifact")
    target_matrix_files = [item for item in files if isinstance(item, dict) and item.get("role") == "target_matrix"]
    if len(target_matrix_files) == 1 and preflight.get("target_matrix_file_sha256") != target_matrix_files[0].get("sha256"):
        errors.append("preflight.target_matrix_file_sha256 does not match the target matrix artifact")
    if sorted(file_variants) != sorted(variants):
        errors.append("target_probe files must exactly match matrix.variants")
    if len(files) != len(variants) + 5:
        errors.append("files must contain one probe per target plus matrix_run, matrix_report, probe_summary, preflight_report and target_matrix")
    if any(role not in roles for role in ("matrix_run", "matrix_report", "probe_summary", "preflight_report", "target_matrix")):
        errors.append("matrix_run, matrix_report and probe_summary records are required")
    return errors


def validate_approval(manifest: Any, approval: Any) -> list[str]:
    """验证审批记录是否针对这份证据清单，且具备可审计的维护者决策信息。"""
    errors = validate_evidence_manifest(manifest)
    if errors:
        return ["evidence manifest invalid: " + "; ".join(errors)]
    if not isinstance(approval, dict):
        return ["live evidence approval must be a JSON object"]
    if approval.get("schema_version") != "1.0.0":
        errors.append("approval schema_version must be 1.0.0")
    if approval.get("approved") is not True:
        errors.append("approval.approved must be true")
    if approval.get("evidence_sha256") != manifest.get("evidence_sha256"):
        errors.append("approval.evidence_sha256 does not match the evidence manifest")
    if approval.get("environment_id") != manifest.get("environment_id"):
        errors.append("approval.environment_id does not match the evidence environment")
    reviewer = approval.get("reviewer")
    if not isinstance(reviewer, str) or not GITHUB_LOGIN_RE.fullmatch(reviewer):
        errors.append("approval.reviewer must be a GitHub login")
    decision_id = approval.get("decision_id")
    if not isinstance(decision_id, str) or not DECISION_RE.fullmatch(decision_id):
        errors.append("approval.decision_id must match DEC-<decision>")
    if not _aware_timestamp(approval.get("approved_at")):
        errors.append("approval.approved_at must be an ISO-8601 timestamp with timezone")
    review_url = approval.get("review_url")
    if (not isinstance(review_url, str) or not review_url.startswith("https://github.com/")
            or "/pull/" not in review_url):
        errors.append("approval.review_url must point to a GitHub pull request review")
    return errors

def verify_evidence_files(manifest: Any, artifact_root) -> list[str]:
    """按清单逐个复核下载的矩阵产物文件字节和 SHA-256。"""
    from pathlib import Path

    errors = validate_evidence_manifest(manifest)
    if errors:
        return ["evidence manifest invalid: " + "; ".join(errors)]
    root = Path(artifact_root).resolve()
    for item in manifest["files"]:
        candidate = (root / item["relative_path"]).resolve()
        if root not in candidate.parents:
            errors.append(f"artifact path escapes evidence root: {item['relative_path']}")
            continue
        try:
            raw = candidate.read_bytes()
        except OSError:
            errors.append(f"evidence artifact is missing or unreadable: {item['relative_path']}")
            continue
        if len(raw) != item["size_bytes"]:
            errors.append(f"evidence artifact size mismatch: {item['relative_path']}")
        if hashlib.sha256(raw).hexdigest() != item["sha256"]:
            errors.append(f"evidence artifact SHA-256 mismatch: {item['relative_path']}")
            continue
        if item.get("role") in {"preflight_report", "target_matrix"}:
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except (UnicodeError, json.JSONDecodeError):
                errors.append(f"evidence artifact is not valid UTF-8 JSON: {item['relative_path']}")
                continue
            if not isinstance(parsed, dict):
                errors.append(f"evidence artifact must contain a JSON object: {item['relative_path']}")
                continue
            if item.get("role") == "target_matrix":
                if canonical_sha256(parsed) != manifest["preflight"]["target_matrix_sha256"]:
                    errors.append("target matrix canonical digest does not match preflight binding")
            else:
                preflight = manifest["preflight"]
                workflow = manifest["workflow"]
                if (parsed.get("schema_version") != "1.0.0"
                        or parsed.get("report_id") != "car-monit-api.isolated-environment-preflight"
                        or parsed.get("status") != "READY" or parsed.get("errors") != []
                        or parsed.get("source_revision") != manifest.get("source_revision")
                        or parsed.get("catalog_sha256") != preflight.get("catalog_sha256")
                        or parsed.get("target_matrix_sha256") != preflight.get("target_matrix_sha256")
                        or parsed.get("environment_id_sha256") != preflight.get("environment_id_sha256")):
                    errors.append("preflight report content does not match manifest bindings")
                preflight_workflow = parsed.get("workflow")
                if (not isinstance(preflight_workflow, dict)
                        or preflight_workflow.get("repository") != workflow.get("repository")
                        or preflight_workflow.get("ref") != workflow.get("ref")
                        or preflight_workflow.get("run_id") != workflow.get("run_id")
                        or preflight_workflow.get("run_attempt") != workflow.get("run_attempt")):
                    errors.append("preflight report workflow context does not match evidence manifest")
    return errors

