#!/usr/bin/env python3
"""从完整矩阵产物生成待审批的真实运行证据清单；不授予审批状态。"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from live_evidence import BUILD_REF_RE, ENVIRONMENT_RE, canonical_sha256, validate_evidence_manifest
import behavior_compare

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
REVISION_RE = re.compile(r"^[0-9a-f]{40}$")
VARIANT_RE = re.compile(r"^[a-z][a-z0-9_-]{0,31}$")


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def file_record(path: Path, role: str, **metadata: Any) -> dict[str, Any]:
    raw = path.read_bytes()
    return {
        "name": path.name,
        "role": role,
        "size_bytes": len(raw),
        "sha256": hashlib.sha256(raw).hexdigest(),
        **metadata,
    }


def build_manifest(matrix_run: dict[str, Any], artifact_dir: Path, source_revision: str,
                   environment_id: str, repository: str, ref: str,
                   workflow_run_id: int, workflow_run_attempt: int,
                   matrix_run_path: Path, matrix_report_path: Path,
                   approved_catalog_sha256: str,
                   expected_scenarios: dict[str, dict[str, Any]],
                   preflight_report: dict[str, Any] | None = None,
                   preflight_report_path: Path | None = None,
                   target_matrix_sha256: str | None = None,
                   target_matrix_path: Path | None = None) -> dict[str, Any]:
    if not REVISION_RE.fullmatch(source_revision):
        raise ValueError("source revision must be a full 40-character commit SHA")
    if repository != "kai-cn/car-monit-api" or ref != "refs/heads/master":
        raise ValueError("live evidence can only be registered for kai-cn/car-monit-api on refs/heads/master")
    if not environment_id or not ENVIRONMENT_RE.fullmatch(environment_id):
        raise ValueError("isolated environment ID is missing or invalid")
    if any(not isinstance(value, int) or isinstance(value, bool) or value <= 0
           for value in (workflow_run_id, workflow_run_attempt)):
        raise ValueError("workflow run ID and attempt must be positive integers")

    if not SHA256_RE.fullmatch(approved_catalog_sha256):
        raise ValueError("approved catalog SHA-256 is invalid")
    if not expected_scenarios:
        raise ValueError("approved catalog contains no enabled behavior scenarios")
    expected_behavior_ids = set(expected_scenarios)
    if matrix_run.get("schema_version") != "1.0.0" or matrix_run.get("probe_complete") is not True:
        raise ValueError("matrix run is not a completed schema 1.0.0 probe")
    probe = matrix_run.get("probe_summary")
    comparison = matrix_run.get("comparison")
    if not isinstance(probe, dict) or probe.get("complete") is not True:
        raise ValueError("probe summary is incomplete")
    if probe.get("failures") != []:
        raise ValueError("matrix probe contains failures")
    matrix_summary = load_json(artifact_dir / "matrix-summary.json")
    if matrix_summary != probe:
        raise ValueError("probes/matrix-summary.json does not match matrix-run.json probe_summary")
    if not isinstance(comparison, dict):
        raise ValueError("cross-target comparison is missing")
    comparison_blocking = comparison.get("blocking_count")
    if (not isinstance(comparison_blocking, int) or isinstance(comparison_blocking, bool)
            or comparison_blocking != 0):
        raise ValueError("cross-target comparison is missing or has blocking verdicts")

    scenario_count = probe.get("scenario_count")
    target_count = probe.get("target_count")
    results = probe.get("results")
    if not isinstance(scenario_count, int) or isinstance(scenario_count, bool) or scenario_count < 1:
        raise ValueError("matrix scenario_count must be positive")
    if not isinstance(target_count, int) or isinstance(target_count, bool) or target_count < 2:
        raise ValueError("matrix target_count must be at least two")
    if not isinstance(results, list) or len(results) != target_count:
        raise ValueError("matrix target results do not match target_count")
    if len(expected_behavior_ids) != scenario_count:
        raise ValueError("matrix scenario_count does not match enabled approved catalog scenarios")
    if (not isinstance(comparison.get("variant_count"), int)
            or isinstance(comparison.get("variant_count"), bool)
            or comparison.get("variant_count") != target_count):
        raise ValueError("comparison variant_count does not match matrix target_count")
    expected_pair_count = target_count * (target_count - 1)
    if (not isinstance(comparison.get("pair_count"), int)
            or isinstance(comparison.get("pair_count"), bool)
            or comparison.get("pair_count") != expected_pair_count):
        raise ValueError("comparison does not contain all directed target pairs")
    pairs = comparison.get("pairs")
    if not isinstance(pairs, list) or len(pairs) != expected_pair_count:
        raise ValueError("comparison pair details are incomplete")
    target_names: list[str] = []
    for item in results:
        if not isinstance(item, dict):
            raise ValueError("matrix target result must be an object")
        name = item.get("variant")
        if not isinstance(name, str) or not VARIANT_RE.fullmatch(name) or name in target_names:
            raise ValueError("matrix target variants are invalid or duplicated")
        target_names.append(name)
    expected_pairs = {
        (left, right) for left in target_names for right in target_names if left != right
    }
    observed_pairs: set[tuple[str, str]] = set()
    pair_blocking_sum = 0
    for pair in pairs:
        if not isinstance(pair, dict):
            raise ValueError("comparison pair entries must be objects")
        baseline = pair.get("baseline")
        candidate = pair.get("candidate")
        if not isinstance(baseline, str) or not isinstance(candidate, str):
            raise ValueError("comparison pair target names must be strings")
        pair_id = (baseline, candidate)
        if pair_id not in expected_pairs or pair_id in observed_pairs:
            raise ValueError("comparison directed pair is invalid or duplicated")
        observed_pairs.add(pair_id)
        pair_count = pair.get("scenario_count")
        if (not isinstance(pair_count, int) or isinstance(pair_count, bool)
                or pair_count != scenario_count):
            raise ValueError("comparison pair scenario coverage is incomplete")
        blocking_count = pair.get("blocking_count")
        if not isinstance(blocking_count, int) or isinstance(blocking_count, bool) or blocking_count < 0:
            raise ValueError("comparison pair blocking_count is invalid")
        pair_blocking_sum += blocking_count
    if observed_pairs != expected_pairs or pair_blocking_sum != comparison_blocking:
        raise ValueError("comparison pair details do not match the aggregate summary")

    target_files: list[dict[str, Any]] = []
    behavior_sets: list[set[str]] = []
    variants: list[str] = []
    for result in results:
        if not isinstance(result, dict):
            raise ValueError("matrix target result must be an object")
        variant = result.get("variant")
        if not isinstance(variant, str) or not VARIANT_RE.fullmatch(variant) or variant in variants:
            raise ValueError("matrix target variant is missing, invalid or duplicated")
        result_scenarios = result.get("scenario_count")
        if (not isinstance(result_scenarios, int) or isinstance(result_scenarios, bool)
                or result_scenarios != scenario_count):
            raise ValueError(f"{variant}: matrix result does not cover every scenario")
        expected_name = f"{variant}.json"
        reported_path = result.get("artifact")
        if not isinstance(reported_path, str) or Path(reported_path).name != expected_name:
            raise ValueError(f"{variant}: matrix artifact path does not match its target")
        artifact_path = artifact_dir / expected_name
        artifact = load_json(artifact_path)
        if artifact.get("schema_version") != "1.0.0" or artifact.get("variant") != variant:
            raise ValueError(f"{variant}: probe artifact schema or variant mismatch")
        if artifact.get("environment_id") != environment_id:
            raise ValueError(f"{variant}: probe artifact environment ID mismatch")
        if artifact.get("mode") != "full" or artifact.get("error") is not None:
            raise ValueError(f"{variant}: probe artifact is incomplete or contains an execution error")
        build_ref = artifact.get("build_ref")
        if (not isinstance(build_ref, str)
                or not (REVISION_RE.fullmatch(build_ref)
                        or re.fullmatch(r"sha256:[0-9a-f]{64}", build_ref))):
            raise ValueError(f"{variant}: deployed build ref must be a full Git commit SHA or SHA-256 digest")
        build_identity = artifact.get("build_identity")
        if (not isinstance(build_identity, dict) or build_identity.get("schema_version") != "1.0.0"
                or build_identity.get("verified") is not True
                or build_identity.get("variant") != variant
                or build_identity.get("build_ref") != build_ref
                or build_identity.get("environment_id") != environment_id
                or not isinstance(build_identity.get("identity_sha256"), str)
                or not SHA256_RE.fullmatch(build_identity.get("identity_sha256", ""))):
            raise ValueError(f"{variant}: runtime build identity attestation is missing or inconsistent")

        if not isinstance(build_ref, str) or not BUILD_REF_RE.fullmatch(build_ref):
            raise ValueError(f"{variant}: deployed build ref must be a full Git commit SHA or SHA-256 digest")
        deployment_identity = artifact.get("deployment_identity")
        if not isinstance(deployment_identity, dict) or set(deployment_identity) != {
            "schema_version", "status", "environment_id", "variant", "build_ref", "identity_sha256"
        }:
            raise ValueError(f"{variant}: verified deployment identity evidence is missing or malformed")
        deployment_identity_payload = {
            "schema_version": deployment_identity.get("schema_version"),
            "environment_id": deployment_identity.get("environment_id"),
            "variant": deployment_identity.get("variant"),
            "build_ref": deployment_identity.get("build_ref"),
        }
        if (deployment_identity.get("schema_version") != "1.0.0"
                or deployment_identity.get("status") != "VERIFIED"
                or deployment_identity.get("environment_id") != environment_id
                or deployment_identity.get("variant") != variant
                or deployment_identity.get("build_ref") != build_ref
                or deployment_identity.get("identity_sha256") != canonical_sha256(deployment_identity_payload)):
            raise ValueError(f"{variant}: deployment identity does not match target artifact or its digest")
        endpoints = artifact.get("endpoints")
        if (not isinstance(endpoints, list) or len(endpoints) != scenario_count
                or artifact.get("endpoint_count") != scenario_count):
            raise ValueError(f"{variant}: endpoint evidence count does not match matrix scenario count")
        behavior_ids: set[str] = set()
        for endpoint in endpoints:
            if not isinstance(endpoint, dict):
                raise ValueError(f"{variant}: endpoint evidence must be an object")
            behavior_id = endpoint.get("behavior_id")
            if not isinstance(behavior_id, str) or not behavior_id or behavior_id in behavior_ids:
                raise ValueError(f"{variant}: behavior IDs must be present and unique")
            behavior_ids.add(behavior_id)
            expected_scenario = expected_scenarios.get(behavior_id)
            if expected_scenario is None:
                raise ValueError(f"{variant}/{behavior_id}: scenario is not enabled in the approved catalog")
            if endpoint.get("method") != expected_scenario.get("method"):
                raise ValueError(f"{variant}/{behavior_id}: HTTP method does not match the approved catalog")
            if endpoint.get("endpoint") != expected_scenario.get("path"):
                raise ValueError(f"{variant}/{behavior_id}: route template does not match the approved catalog")
            digest = endpoint.get("sha256_full")
            request_digest = endpoint.get("request_sha256")
            if not isinstance(digest, str) or not SHA256_RE.fullmatch(digest):
                raise ValueError(f"{variant}/{behavior_id}: response digest is invalid")
            if not isinstance(request_digest, str) or not SHA256_RE.fullmatch(request_digest):
                raise ValueError(f"{variant}/{behavior_id}: request digest is invalid")
            status = endpoint.get("status")
            if not isinstance(status, int) or isinstance(status, bool) or not 100 <= status <= 599:
                raise ValueError(f"{variant}/{behavior_id}: HTTP status is invalid")
            samples = endpoint.get("stability_samples")
            if not isinstance(samples, list) or not samples:
                raise ValueError(f"{variant}/{behavior_id}: stability samples are missing")
            expected_repeat = expected_scenario.get(
                "repeat", 3 if expected_scenario.get("method") in {"GET", "HEAD", "OPTIONS"} else 1
            )
            if (not isinstance(expected_repeat, int) or isinstance(expected_repeat, bool)
                    or expected_repeat < 1 or len(samples) != expected_repeat):
                raise ValueError(f"{variant}/{behavior_id}: stability sample count does not match the approved scenario")
            for sample in samples:
                if (not isinstance(sample, dict) or sample.get("status") != status
                        or sample.get("sha256_full") != digest or sample.get("error") is not None):
                    raise ValueError(f"{variant}/{behavior_id}: stability samples are inconsistent")
            if endpoint.get("stable") is not True or endpoint.get("error") is not None:
                raise ValueError(f"{variant}/{behavior_id}: endpoint is unstable or has an execution error")
            if (endpoint.get("body_preview_captured") is not False
                    or endpoint.get("body") not in ("", None)
                    or "body_preview" in endpoint):
                raise ValueError(f"{variant}/{behavior_id}: response body preview is not eligible for attested evidence")
        if behavior_ids != expected_behavior_ids:
            raise ValueError(f"{variant}: behavior IDs do not exactly match enabled approved catalog scenarios")
        if len(behavior_ids) != scenario_count:
            raise ValueError(f"{variant}: behavior coverage is incomplete")
        behavior_sets.append(behavior_ids)
        variants.append(variant)
        target_files.append(file_record(
            artifact_path, "target_probe", relative_path=f"probes/{variant}.json",
            variant=variant, environment_id=environment_id,
            build_ref=build_ref, identity_sha256=build_identity["identity_sha256"],
            endpoint_count=len(endpoints)
        ))

    if any(values != behavior_sets[0] for values in behavior_sets[1:]):
        raise ValueError("target artifacts do not contain the same behavior ID set")

    if (not isinstance(preflight_report, dict) or preflight_report_path is None
            or target_matrix_sha256 is None or target_matrix_path is None):
        raise ValueError("a validated isolated preflight report and target matrix digest are required")
    if preflight_report.get("schema_version") != "1.0.0" or preflight_report.get("report_id") != "car-monit-api.isolated-environment-preflight":
        raise ValueError("isolated preflight report identity is invalid")
    if preflight_report.get("status") != "READY" or preflight_report.get("errors") != []:
        raise ValueError("isolated preflight report is not READY")
    preflight_workflow = preflight_report.get("workflow")
    if (preflight_report.get("source_revision") != source_revision
            or not isinstance(preflight_workflow, dict)
            or preflight_workflow.get("repository") != repository
            or preflight_workflow.get("ref") != ref
            or preflight_workflow.get("run_id") != workflow_run_id
            or preflight_workflow.get("run_attempt") != workflow_run_attempt):
        raise ValueError("isolated preflight report belongs to a different workflow run")
    if preflight_report.get("catalog_sha256") != approved_catalog_sha256:
        raise ValueError("isolated preflight report catalog digest does not match approved catalog")
    if preflight_report.get("target_matrix_sha256") != target_matrix_sha256:
        raise ValueError("isolated preflight report target matrix digest does not match current matrix")
    if not target_matrix_path.is_file() or canonical_sha256(load_json(target_matrix_path)) != target_matrix_sha256:
        raise ValueError("target matrix artifact does not match preflight digest")
    environment_digest = hashlib.sha256(environment_id.encode("utf-8")).hexdigest()
    if preflight_report.get("environment_id_sha256") != environment_digest:
        raise ValueError("isolated preflight report environment ID does not match")
    preflight_summary = preflight_report.get("summary")
    preflight_targets = preflight_report.get("targets")
    if (not isinstance(preflight_summary, dict)
            or preflight_summary.get("enabled_targets") != target_count
            or preflight_summary.get("enabled_scenarios") != scenario_count
            or preflight_summary.get("blockers") != 0
            or not isinstance(preflight_targets, list)
            or sorted(item.get("variant") for item in preflight_targets if isinstance(item, dict)) != sorted(variants)):
        raise ValueError("isolated preflight report coverage does not match completed matrix")
    if not preflight_report_path.is_file():
        raise ValueError("isolated preflight report artifact is missing")
    on_disk_preflight = load_json(preflight_report_path)
    if on_disk_preflight != preflight_report:
        raise ValueError("isolated preflight report artifact does not match validated report object")

    files = [
        file_record(matrix_run_path, "matrix_run", relative_path="matrix-run.json"),
        file_record(matrix_report_path, "matrix_report", relative_path="matrix-report.json"),
        file_record(artifact_dir / "matrix-summary.json", "probe_summary",
                    relative_path="probes/matrix-summary.json"),
        file_record(preflight_report_path, "preflight_report", relative_path="isolated-preflight-report.json"),
        file_record(target_matrix_path, "target_matrix", relative_path="target-matrix.json"),
        *target_files,
    ]
    manifest: dict[str, Any] = {
        "schema_version": "1.0.0",
        "status": "PENDING_REVIEW",
        "created_at": datetime.now(timezone.utc).isoformat(),
        "source_revision": source_revision,
        "environment_id": environment_id,
        "approved_catalog_sha256": approved_catalog_sha256,
        "preflight": {
            "report_sha256": next(item["sha256"] for item in files if item["role"] == "preflight_report"),
            "catalog_sha256": preflight_report["catalog_sha256"],
            "target_matrix_sha256": preflight_report["target_matrix_sha256"],
            "target_matrix_file_sha256": next(item["sha256"] for item in files if item["role"] == "target_matrix"),
            "environment_id_sha256": preflight_report["environment_id_sha256"],
            "source_revision": preflight_report["source_revision"],
            "workflow_run_id": workflow_run_id,
            "workflow_run_attempt": workflow_run_attempt,
        },
        "enabled_behavior_ids": sorted(expected_behavior_ids),
        "workflow": {
            "repository": repository,
            "ref": ref,
            "commit_sha": source_revision,
            "run_id": workflow_run_id,
            "run_attempt": workflow_run_attempt,
            "run_url": f"https://github.com/{repository}/actions/runs/{workflow_run_id}",
        },
        "matrix": {
            "scenario_count": scenario_count,
            "target_count": target_count,
            "pair_count": comparison["pair_count"],
            "blocking_count": comparison["blocking_count"],
            "completed_matrix_runs": 1,
            "variants": sorted(variants),
        },
        "files": sorted(files, key=lambda item: item["name"]),
    }
    manifest["evidence_sha256"] = canonical_sha256(manifest)
    errors = validate_evidence_manifest(manifest)
    if errors:
        raise ValueError("generated evidence manifest failed validation: " + "; ".join(errors))
    return manifest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", required=True)
    parser.add_argument("--matrix-run", required=True)
    parser.add_argument("--matrix-report", required=True)
    parser.add_argument("--artifact-dir", required=True)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--environment-id", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--ref", required=True)
    parser.add_argument("--workflow-run-id", required=True, type=int)
    parser.add_argument("--workflow-run-attempt", required=True, type=int)
    parser.add_argument("--preflight-report", required=True)
    parser.add_argument("--target-matrix", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        catalog_path = Path(args.catalog)
        catalog = load_json(catalog_path)
        catalog_errors = behavior_compare.validate_catalog(catalog)
        if catalog_errors:
            raise ValueError("approved catalog is invalid: " + "; ".join(catalog_errors))
        expected_scenarios = {
            item["behavior_id"]: item for item in catalog.get("scenarios", [])
            if isinstance(item, dict) and item.get("enabled") is True
        }
        catalog_sha256 = canonical_sha256(catalog)
        matrix_run_path = Path(args.matrix_run)
        matrix_report_path = Path(args.matrix_report)
        comparison_file = load_json(matrix_report_path)
        matrix_run = load_json(matrix_run_path)
        if matrix_run.get("comparison") != comparison_file:
            raise ValueError("matrix-report.json does not match matrix-run.json comparison")
        manifest = build_manifest(
            matrix_run, Path(args.artifact_dir), args.source_revision, args.environment_id,
            args.repository, args.ref, args.workflow_run_id, args.workflow_run_attempt,
            matrix_run_path, matrix_report_path, catalog_sha256, expected_scenarios,
            preflight_report=load_json(Path(args.preflight_report)),
            preflight_report_path=Path(args.preflight_report),
            target_matrix_sha256=canonical_sha256(load_json(Path(args.target_matrix))),
            target_matrix_path=Path(args.target_matrix),
        )
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(
            "LIVE_EVIDENCE_REGISTERED "
            f"status={manifest['status']} evidence_sha256={manifest['evidence_sha256']} "
            f"targets={manifest['matrix']['target_count']} scenarios={manifest['matrix']['scenario_count']}"
        )
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
