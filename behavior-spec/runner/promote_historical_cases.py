#!/usr/bin/env python3
"""Promote only explicitly reviewed historical drafts into the approved catalog.

Historical request values are never recovered or synthesized. A promotion entry
must provide a complete synthetic scenario, approved Oracle record, and validated
fixture manifest. Unmapped routes and method mismatches cannot be promoted.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
COMPARE_PATH = Path(__file__).with_name("behavior_compare.py")
COMPARE_SPEC = importlib.util.spec_from_file_location("behavior_compare", COMPARE_PATH)
behavior_compare = importlib.util.module_from_spec(COMPARE_SPEC)
assert COMPARE_SPEC and COMPARE_SPEC.loader
COMPARE_SPEC.loader.exec_module(behavior_compare)

FIXTURE_SPEC = importlib.util.spec_from_file_location(
    "validate_fixture", Path(__file__).with_name("validate_fixture.py")
)
validate_fixture = importlib.util.module_from_spec(FIXTURE_SPEC)
assert FIXTURE_SPEC and FIXTURE_SPEC.loader
FIXTURE_SPEC.loader.exec_module(validate_fixture)

PLACEHOLDER = re.compile(r"\{([^/{}]+)\}")
ENV_REF = re.compile(r"^[A-Z][A-Z0-9_]*$")


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read JSON input {path}: {type(exc).__name__}") from None


def _request_binding_names(values: Any, field: str, behavior_id: str) -> set[str]:
    if not isinstance(values, dict):
        raise ValueError(f"{behavior_id}: {field} must be an object")
    for key, value in values.items():
        if not isinstance(key, str) or not key:
            raise ValueError(f"{behavior_id}: {field} contains an invalid name")
        if isinstance(value, dict):
            if set(value) != {"$env"} or not isinstance(value["$env"], str) or not ENV_REF.fullmatch(value["$env"]):
                raise ValueError(f"{behavior_id}: {field}.{key} has an invalid environment reference")
    return set(values)


def validate_promotion(draft: dict[str, Any], scenario: Any, repo_root: Path) -> list[str]:
    errors: list[str] = []
    bid = draft["behavior_id"]
    prefix = f"{bid}: "
    if draft.get("route_review") != "FIXTURE_REQUIRED":
        return [prefix + "only FIXTURE_REQUIRED drafts can be promoted"]
    if not isinstance(scenario, dict):
        return [prefix + "scenario must be a complete object"]
    if scenario.get("behavior_id") != bid:
        errors.append(prefix + "scenario behavior_id must match historical draft")
    if scenario.get("enabled") is not True:
        errors.append(prefix + "promoted scenario must be explicitly enabled")
    if scenario.get("source") not in {"JAVA_OBSERVED", "PRODUCT_SPEC", "FIXED_EXPECTATION", "SECURITY_POLICY"}:
        errors.append(prefix + "scenario source must be resolved")
    template = draft.get("request_template", {})
    if scenario.get("method") != template.get("method") or scenario.get("path") != template.get("path"):
        errors.append(prefix + "method/path must match the reviewed historical route template")
    path_names = set(PLACEHOLDER.findall(template.get("path", "")))
    try:
        actual_path_names = _request_binding_names(scenario.get("path_params", {}), "path_params", bid)
    except ValueError as exc:
        errors.append(str(exc))
        actual_path_names = set()
    if actual_path_names != path_names:
        errors.append(prefix + "path_params must exactly bind route placeholders")
    query_names = set(template.get("query", {}))
    try:
        actual_query_names = _request_binding_names(scenario.get("query", {}), "query", bid)
    except ValueError as exc:
        errors.append(str(exc))
        actual_query_names = set()
    if actual_query_names != query_names:
        errors.append(prefix + "query parameter names must match the historical request metadata")
    for key, value in scenario.get("query", {}).items() if isinstance(scenario.get("query"), dict) else []:
        valid_scalar = isinstance(value, (str, int, float, bool)) or value is None
        valid_array = isinstance(value, list) and all(isinstance(item, (str, int, float, bool)) or item is None for item in value)
        valid_env = isinstance(value, dict) and set(value) == {"$env"} and isinstance(value["$env"], str) and ENV_REF.fullmatch(value["$env"])
        if not (valid_scalar or valid_array or valid_env):
            errors.append(prefix + f"query.{key} must be a scalar, scalar array, or environment reference")
    if template.get("body_present_in_history") is True and "body" not in scenario:
        errors.append(prefix + "historical body presence requires a reviewed synthetic body")
    if "body" in scenario:
        try:
            json.dumps(scenario["body"], ensure_ascii=False)
        except (TypeError, ValueError):
            errors.append(prefix + "synthetic body must be JSON serializable")
    fixture_ref = scenario.get("fixture_ref")
    if not isinstance(fixture_ref, str) or not fixture_ref.startswith("behavior-spec/fixtures/") or not fixture_ref.endswith(".json") or ".." in Path(fixture_ref).parts:
        errors.append(prefix + "fixture_ref must point to a JSON manifest under behavior-spec/fixtures/")
    else:
        manifest_path = (repo_root / fixture_ref).resolve()
        fixture_root = (repo_root / "behavior-spec" / "fixtures").resolve()
        if fixture_root not in manifest_path.parents or not manifest_path.is_file():
            errors.append(prefix + "fixture manifest does not exist under the fixture root")
        else:
            try:
                manifest = validate_fixture.load_manifest(str(manifest_path))
                fixture_errors = validate_fixture.validate_manifest(manifest, repo_root)
                if fixture_errors:
                    errors.append(prefix + "fixture manifest invalid: " + "; ".join(fixture_errors))
                oracle = scenario.get("oracle_record")
                if isinstance(oracle, dict) and oracle.get("fixture_id") != manifest.get("fixture_id"):
                    errors.append(prefix + "Oracle fixture_id does not match fixture manifest")
            except ValueError as exc:
                errors.append(prefix + str(exc))
    oracle = scenario.get("oracle_record")
    if not isinstance(oracle, dict):
        errors.append(prefix + "approved oracle_record is required")
    else:
        if oracle.get("behavior_id") != bid or oracle.get("approved") is not True:
            errors.append(prefix + "Oracle must explicitly approve this behavior_id")
        if oracle.get("source") != scenario.get("source"):
            errors.append(prefix + "Oracle source must match scenario source")
        if not isinstance(oracle.get("evidence"), list) or not oracle["evidence"] or any(not isinstance(x, str) or not x.strip() for x in oracle["evidence"]):
            errors.append(prefix + "Oracle requires non-empty evidence references")
        for field in ("reviewer", "decision_id", "approved_at"):
            if not isinstance(oracle.get(field), str) or not oracle[field].strip():
                errors.append(prefix + f"Oracle {field} is required")
        if not isinstance(oracle.get("decision_id"), str) or not re.fullmatch(r"DEC-[A-Z0-9-]+", oracle["decision_id"]):
            errors.append(prefix + "Oracle decision_id must match DEC-[A-Z0-9-]+")
    assertions = scenario.get("assertions")
    if not isinstance(assertions, dict) or not isinstance(assertions.get("status"), int) or isinstance(assertions.get("status"), bool):
        errors.append(prefix + "approved HTTP status assertion is required")
    comparison = scenario.get("comparison")
    if not isinstance(comparison, dict) or comparison.get("mode") == "observe":
        errors.append(prefix + "promotion requires an explicit comparable Oracle, not observe-only mode")
    return errors


def build_catalog(drafts: dict[str, Any], ledger: dict[str, Any],
                  base_catalog: dict[str, Any], repo_root: Path) -> tuple[dict[str, Any], dict[str, Any]]:
    if drafts.get("status") != "DRAFT_NOT_EXECUTABLE" or not isinstance(drafts.get("scenarios"), list):
        raise ValueError("historical drafts must be a DRAFT_NOT_EXECUTABLE catalog")
    entries = ledger.get("reviews") if isinstance(ledger, dict) else None
    if not isinstance(entries, list):
        raise ValueError("review ledger must contain a reviews array")
    draft_by_id = {item["behavior_id"]: item for item in drafts["scenarios"]}
    seen: set[str] = set()
    promoted: list[dict[str, Any]] = []
    rejected: list[dict[str, str]] = []
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ValueError(f"reviews[{index}] must be an object")
        bid = entry.get("behavior_id")
        if not isinstance(bid, str) or bid not in draft_by_id:
            raise ValueError(f"reviews[{index}] references an unknown historical behavior_id")
        if bid in seen:
            raise ValueError(f"duplicate review for {bid}")
        seen.add(bid)
        if entry.get("decision") != "APPROVED":
            rejected.append({"behavior_id": bid, "reason": "review decision is not APPROVED"})
            continue
        errors = validate_promotion(draft_by_id[bid], entry.get("scenario"), repo_root)
        if errors:
            raise ValueError("promotion rejected: " + "; ".join(errors))
        promoted.append(entry["scenario"])
    existing = base_catalog.get("scenarios")
    if not isinstance(existing, list):
        raise ValueError("base approved catalog must contain scenarios")
    existing_ids = {item.get("behavior_id") for item in existing if isinstance(item, dict)}
    duplicate_ids = existing_ids.intersection(item["behavior_id"] for item in promoted)
    if duplicate_ids:
        raise ValueError("promoted behavior_id already exists in base catalog: " + ", ".join(sorted(duplicate_ids)))
    result = dict(base_catalog)
    result["scenarios"] = existing + promoted
    catalog_errors = behavior_compare.validate_catalog(result)
    if catalog_errors:
        raise ValueError("resulting catalog failed behavior validation: " + "; ".join(catalog_errors))
    report = {
        "schema_version": "1.0.0",
        "draft_total": len(drafts["scenarios"]),
        "reviewed_total": len(seen),
        "promoted_total": len(promoted),
        "pending_total": len(drafts["scenarios"]) - len(seen),
        "not_approved_total": len(rejected),
        "promoted_behavior_ids": [item["behavior_id"] for item in promoted],
        "not_approved": rejected,
        "unreviewed_route_categories": drafts.get("summary", {}).get("by_route_review", {}),
        "note": "No historical request values were recovered. Only complete synthetic, Oracle-approved review entries were promoted."
    }
    return result, report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drafts", required=True)
    parser.add_argument("--ledger", required=True)
    parser.add_argument("--base-catalog", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--report", required=True)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        drafts, ledger, base = load_json(args.drafts), load_json(args.ledger), load_json(args.base_catalog)
        catalog, report = build_catalog(drafts, ledger, base, ROOT)
        for path, value in ((args.output, catalog), (args.report, report)):
            rendered = json.dumps(value, ensure_ascii=False, indent=2) + "\n"
            target = Path(path)
            if args.check:
                try:
                    current = json.loads(target.read_text(encoding="utf-8"))
                except (OSError, UnicodeError, json.JSONDecodeError):
                    current = None
                if current != value:
                    print(f"DRIFT: {path} differs from promotion inputs", file=sys.stderr)
                    return 1
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(rendered, encoding="utf-8")
        print(f"HISTORICAL_PROMOTION_OK reviewed={report['reviewed_total']} promoted={report['promoted_total']} pending={report['pending_total']}")
        return 0
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
