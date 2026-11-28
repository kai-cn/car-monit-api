#!/usr/bin/env python3
"""Offline, language-neutral comparison for parity_probe.py JSON artifacts.

No network access, database access, third-party packages, or mutation is performed.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


SOURCES = {"JAVA_OBSERVED", "PRODUCT_SPEC", "FIXED_EXPECTATION", "SECURITY_POLICY", "UNRESOLVED"}
VERDICTS = {
    "PASS_EXACT", "PASS_SEMANTIC", "DIFF_STATUS", "DIFF_BODY",
    "MISSING_ROUTE", "NONDET", "UNRESOLVED", "INVALID_ENV",
}


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read valid UTF-8 JSON from {path}: {exc}") from exc


def validate_catalog(catalog: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(catalog, dict):
        return ["catalog must be a JSON object"]
    for key in ("schema_version", "catalog_id", "scenarios"):
        if key not in catalog:
            errors.append(f"catalog missing required field: {key}")
    scenarios = catalog.get("scenarios", [])
    if not isinstance(scenarios, list):
        return errors + ["scenarios must be an array"]
    seen: set[str] = set()
    for index, scenario in enumerate(scenarios):
        prefix = f"scenarios[{index}]"
        if not isinstance(scenario, dict):
            errors.append(f"{prefix} must be an object")
            continue
        for key in ("behavior_id", "domain", "title", "description", "method", "path",
                    "risk", "source", "assertions", "comparison", "enabled"):
            if key not in scenario:
                errors.append(f"{prefix} missing {key}")
        behavior_id = scenario.get("behavior_id")
        if isinstance(behavior_id, str):
            if behavior_id in seen:
                errors.append(f"duplicate behavior_id: {behavior_id}")
            seen.add(behavior_id)
        if scenario.get("source") not in SOURCES:
            errors.append(f"{prefix} has invalid source")
        if scenario.get("method") not in {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}:
            errors.append(f"{prefix} has invalid method")
        path = scenario.get("path")
        if not isinstance(path, str) or not path.startswith("/"):
            errors.append(f"{prefix} path must start with /")
        assertions = scenario.get("assertions")
        if not isinstance(assertions, dict) or "status" not in assertions or "body_mode" not in assertions:
            errors.append(f"{prefix} assertions must define status and body_mode")
        comparison = scenario.get("comparison")
        if not isinstance(comparison, dict):
            errors.append(f"{prefix} comparison must be an object")
        else:
            if comparison.get("mode") not in {"exact", "semantic", "observe"}:
                errors.append(f"{prefix} comparison.mode is invalid")
            ignores = comparison.get("ignore_json_paths")
            if not isinstance(ignores, list) or any(
                not isinstance(item, str) or not item.startswith("$") for item in ignores
            ):
                errors.append(f"{prefix} ignore_json_paths must contain JSONPath-like strings")
        if scenario.get("enabled") is True and scenario.get("source") == "UNRESOLVED":
            errors.append(f"{prefix} cannot be enabled while source is UNRESOLVED")
    return errors


def _remove_json_path(value: Any, path: str) -> Any:
    """Remove a deliberately supported JSONPath subset: $.a.b and $.a[*].b."""
    if not path.startswith("$."):
        raise ValueError(f"unsupported JSONPath (must start with $.): {path}")
    parts = path[2:].split(".")

    def remove(node: Any, remaining: list[str]) -> None:
        if not remaining:
            return
        part = remaining[0]
        wildcard = part.endswith("[*]")
        key = part[:-3] if wildcard else part
        if isinstance(node, dict) and key in node:
            if len(remaining) == 1:
                node.pop(key, None)
            elif wildcard and isinstance(node[key], list):
                for child in node[key]:
                    remove(child, remaining[1:])
            else:
                remove(node[key], remaining[1:])
        elif isinstance(node, list) and key == "*":
            for child in node:
                remove(child, remaining[1:])

    import copy
    result = copy.deepcopy(value)
    remove(result, parts)
    return result


def _body_value(endpoint: dict[str, Any], mode: str, ignores: list[str]) -> tuple[str, Any]:
    body = endpoint.get("body", "")
    if not isinstance(body, str):
        body = json.dumps(body, ensure_ascii=False, sort_keys=True)
    if body == "":
        return "empty", None
    try:
        value = json.loads(body)
        if mode == "exact":
            return "json", value
        for path in ignores:
            value = _remove_json_path(value, path)
        return "json", value
    except json.JSONDecodeError:
        return "text", body


def compare(catalog: dict[str, Any], baseline: dict[str, Any], candidate: dict[str, Any]) -> dict[str, Any]:
    base_rows = {row.get("endpoint"): row for row in baseline.get("endpoints", []) if isinstance(row, dict)}
    cand_rows = {row.get("endpoint"): row for row in candidate.get("endpoints", []) if isinstance(row, dict)}
    results = []
    for scenario in catalog.get("scenarios", []):
        if not scenario.get("enabled", False):
            continue
        behavior_id = scenario["behavior_id"]
        path = scenario["path"]
        left, right = base_rows.get(path), cand_rows.get(path)
        row = {"behavior_id": behavior_id, "endpoint": path}
        if scenario.get("source") == "UNRESOLVED":
            row.update(verdict="UNRESOLVED", reason="oracle source has not been adjudicated")
        elif left is None or right is None:
            row.update(verdict="MISSING_ROUTE", reason="missing from " + ("baseline" if left is None else "candidate"))
        elif left.get("stable") is False or right.get("stable") is False:
            row.update(verdict="NONDET", reason="one or both probe captures are unstable")
        elif left.get("status") != right.get("status"):
            row.update(verdict="DIFF_STATUS", status=[left.get("status"), right.get("status")])
        else:
            comparison = scenario.get("comparison", {})
            mode = comparison.get("mode", "semantic")
            if mode == "observe":
                row.update(verdict="UNRESOLVED", reason="observe-only scenario has no approved comparison oracle")
            else:
                ignores = comparison.get("ignore_json_paths", [])
                left_body = _body_value(left, mode, ignores)
                right_body = _body_value(right, mode, ignores)
                raw_equal = left.get("body", "") == right.get("body", "") and left.get("bytes") == right.get("bytes")
                if raw_equal:
                    row["verdict"] = "PASS_EXACT"
                elif mode == "exact":
                    row.update(verdict="DIFF_BODY", reason="exact comparison requires identical response bytes")
                elif left_body == right_body:
                    row["verdict"] = "PASS_SEMANTIC"
                else:
                    row.update(verdict="DIFF_BODY", reason="response bodies differ after scenario-scoped normalization")
        results.append(row)
    counts = {verdict: sum(1 for row in results if row["verdict"] == verdict) for verdict in sorted(VERDICTS)}
    blocking = sum(count for verdict, count in counts.items() if verdict not in {"PASS_EXACT", "PASS_SEMANTIC"})
    return {
        "schema_version": "1.0.0",
        "baseline_variant": baseline.get("variant"),
        "candidate_variant": candidate.get("variant"),
        "scenario_count": len(results),
        "blocking_count": blocking,
        "counts": counts,
        "results": results,
    }


def write_markdown(report: dict[str, Any], path: str) -> None:
    lines = [
        "# Behavior parity report", "",
        f"- Baseline: {report.get('baseline_variant')}",
        f"- Candidate: {report.get('candidate_variant')}",
        f"- Scenarios: {report['scenario_count']}",
        f"- Blocking verdicts: {report['blocking_count']}", "",
        "| Behavior ID | Endpoint | Verdict | Reason |",
        "| --- | --- | --- | --- |",
    ]
    for row in report["results"]:
        lines.append("| {behavior_id} | {endpoint} | {verdict} | {reason} |".format(
            behavior_id=row["behavior_id"], endpoint=row["endpoint"],
            verdict=row["verdict"], reason=row.get("reason", ""),
        ))
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    validate = sub.add_parser("validate")
    validate.add_argument("--catalog", required=True)
    run = sub.add_parser("compare")
    run.add_argument("--catalog", required=True)
    run.add_argument("--baseline", required=True)
    run.add_argument("--candidate", required=True)
    run.add_argument("--json-out", required=True)
    run.add_argument("--md-out", required=True)
    args = parser.parse_args()
    try:
        catalog = load_json(args.catalog)
        errors = validate_catalog(catalog)
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        if args.command == "validate":
            print(f"CATALOG_OK scenarios={len(catalog['scenarios'])}")
            return 0
        baseline, candidate = load_json(args.baseline), load_json(args.candidate)
        if not isinstance(baseline, dict) or not isinstance(candidate, dict):
            raise ValueError("probe artifacts must be JSON objects")
        report = compare(catalog, baseline, candidate)
        Path(args.json_out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.md_out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.json_out).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        write_markdown(report, args.md_out)
        print(f"COMPARE scenarios={report['scenario_count']} blocking={report['blocking_count']}")
        return 1 if report["blocking_count"] else 0
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
