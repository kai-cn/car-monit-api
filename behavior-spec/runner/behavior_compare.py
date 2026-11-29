#!/usr/bin/env python3
"""Offline language-neutral comparator for parity_probe.py artifacts.

The runner never performs HTTP requests or mutates service data. It is deliberately
strict when evidence is incomplete: truncated bodies, unstable probes and unresolved
oracles cannot become PASS verdicts.
"""
from __future__ import annotations

import argparse
import copy
import json
from datetime import datetime, timezone
import re
import sys
from pathlib import Path, PurePosixPath
from typing import Any

SOURCES = {"JAVA_OBSERVED", "PRODUCT_SPEC", "FIXED_EXPECTATION", "SECURITY_POLICY", "UNRESOLVED"}
METHODS = {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}
RISKS = {"low", "medium", "high", "critical"}
MODES = {"exact", "semantic", "observe", "status_only"}
VERDICTS = {
    "PASS_EXACT", "PASS_SEMANTIC", "PASS_STATUS", "DIFF_EXPECTATION", "DIFF_STATUS",
    "DIFF_BODY", "MISSING_ROUTE", "AMBIGUOUS_ROUTE", "NONDET",
    "UNRESOLVED", "INVALID_ENV", "MISSING_SIDE_EFFECT", "DIFF_SIDE_EFFECT",
    "BASELINE_DEFECT", "WAIVED", "UNSUPPORTED",
}


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read valid UTF-8 JSON from {path}: {exc}") from exc


def assertions_is_observe(scenario: dict[str, Any]) -> bool:
    assertions = scenario.get("assertions")
    return isinstance(assertions, dict) and assertions.get("body_mode") == "observe"


def validate_catalog(catalog: Any) -> list[str]:
    errors: list[str] = []
    repo_root = Path(__file__).resolve().parents[2]
    if not isinstance(catalog, dict):
        return ["catalog must be a JSON object"]
    allowed_top = {"schema_version", "catalog_id", "description", "source_contract", "scenarios"}
    for key in sorted(set(catalog) - allowed_top):
        errors.append(f"catalog contains unsupported field: {key}")
    for key in ("schema_version", "catalog_id", "scenarios"):
        if key not in catalog:
            errors.append(f"catalog missing required field: {key}")
    if not isinstance(catalog.get("schema_version"), str) or not re.fullmatch(r"\d+\.\d+\.\d+", catalog["schema_version"]):
        errors.append("schema_version must be semantic version x.y.z")
    if not isinstance(catalog.get("catalog_id"), str) or not catalog["catalog_id"].strip():
        errors.append("catalog_id must be a non-empty string")
    scenarios = catalog.get("scenarios", [])
    if not isinstance(scenarios, list):
        return errors + ["scenarios must be an array"]
    seen: set[str] = set()
    for index, scenario in enumerate(scenarios):
        prefix = f"scenarios[{index}]"
        if not isinstance(scenario, dict):
            errors.append(f"{prefix} must be an object")
            continue
        allowed_scenario = {"behavior_id", "domain", "title", "description", "method", "path",
                            "risk", "source", "assertions", "comparison", "enabled",
                            "disabled_reason", "contract_kind", "waiver", "unsupported_variants",
                            "path_params", "query", "headers", "body", "repeat", "repeat_safe",
                            "capture_body_preview", "oracle_record", "fixture_ref"}
        for key in sorted(set(scenario) - allowed_scenario):
            errors.append(f"{prefix} contains unsupported field: {key}")
        required = ("behavior_id", "domain", "title", "description", "method", "path",
                    "risk", "source", "assertions", "comparison", "enabled")
        for key in required:
            if key not in scenario:
                errors.append(f"{prefix} missing {key}")
        bid = scenario.get("behavior_id")
        behavior_id = bid
        if not isinstance(bid, str) or not re.fullmatch(r"[A-Z][A-Z0-9-]+", bid):
            errors.append(f"{prefix}.behavior_id must match [A-Z][A-Z0-9-]+")
        elif bid in seen:
            errors.append(f"duplicate behavior_id: {bid}")
        else:
            seen.add(bid)
        for key in ("domain", "title", "description"):
            if not isinstance(scenario.get(key), str) or not scenario[key].strip():
                errors.append(f"{prefix}.{key} must be a non-empty string")
        if not isinstance(scenario.get("method"), str) or scenario.get("method") not in METHODS:
            errors.append(f"{prefix}.method is invalid")
        path = scenario.get("path")
        if not isinstance(path, str) or not path.startswith("/") or "?" in path or "#" in path:
            errors.append(f"{prefix}.path must be an absolute route path without query or fragment")
        if not isinstance(scenario.get("risk"), str) or scenario.get("risk") not in RISKS:
            errors.append(f"{prefix}.risk is invalid")
        if not isinstance(scenario.get("source"), str) or scenario.get("source") not in SOURCES:
            errors.append(f"{prefix}.source is invalid")
        path_params = scenario.get("path_params", {})
        if not isinstance(path_params, dict):
            errors.append(f"{prefix}.path_params must be an object")
        elif any(not isinstance(key, str) or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key) for key in path_params):
            errors.append(f"{prefix}.path_params keys must be simple placeholder names")
        for value in path_params.values() if isinstance(path_params, dict) else []:
            scalar = isinstance(value, (str, int, float)) and not isinstance(value, bool)
            env_ref = (isinstance(value, dict) and set(value) == {"$env"} and
                       isinstance(value["$env"], str) and re.fullmatch(r"[A-Z][A-Z0-9_]*", value["$env"]))
            if not scalar and not env_ref:
                errors.append(f"{prefix}.path_params values must be scalar or {{$env: ENV_NAME}} references")
                break
        query = scenario.get("query", {})
        if not isinstance(query, dict):
            errors.append(f"{prefix}.query must be an object")
        headers = scenario.get("headers", {})
        if not isinstance(headers, dict) or any(not isinstance(key, str) or not isinstance(value, (str, dict)) for key, value in headers.items()):
            errors.append(f"{prefix}.headers must be a string-keyed object with string or environment-reference values")
        repeat = scenario.get("repeat", 3 if scenario.get("method") in {"GET", "HEAD", "OPTIONS"} else 1)
        if not isinstance(repeat, int) or isinstance(repeat, bool) or not 1 <= repeat <= 20:
            errors.append(f"{prefix}.repeat must be an integer from 1 to 20")
        if "repeat_safe" in scenario and not isinstance(scenario["repeat_safe"], bool):
            errors.append(f"{prefix}.repeat_safe must be boolean")
        if "capture_body_preview" in scenario and not isinstance(scenario["capture_body_preview"], bool):
            errors.append(f"{prefix}.capture_body_preview must be boolean")
        if "body" in scenario:
            try:
                json.dumps(scenario["body"], ensure_ascii=False)
            except (TypeError, ValueError):
                errors.append(f"{prefix}.body must be JSON serializable")
        comparison = scenario.get("comparison")
        if scenario.get("enabled") is True:
            placeholders = set(re.findall(r"\{([^/{}]+)\}", path or "")) if isinstance(path, str) else set()
            if placeholders != set(path_params):
                errors.append(f"{prefix}: enabled scenario path_params must exactly match route placeholders")
            if scenario.get("source") == "UNRESOLVED":
                errors.append(f"{prefix}: unresolved scenario cannot be enabled")
            if not isinstance(assertions := scenario.get("assertions"), dict) or assertions.get("status") is None:
                errors.append(f"{prefix}: enabled scenario requires an approved expected HTTP status")
            if isinstance(assertions, dict) and assertions.get("body_mode") == "observe" and not (
                isinstance(comparison, dict) and comparison.get("mode") == "status_only"
            ):
                errors.append(f"{prefix}: observe-only scenario can be enabled only with status_only comparison")
            needs_preview = (
                isinstance(comparison, dict) and comparison.get("mode") == "semantic"
            ) or (
                isinstance(assertions, dict) and any(
                    assertions.get(key) for key in ("json_equals", "json_types", "json_lengths")
                )
            )
            if needs_preview and scenario.get("capture_body_preview") is not True:
                errors.append(f"{prefix}: semantic comparison or JSON assertions require capture_body_preview=true")
        assertions = scenario.get("assertions")
        if not isinstance(assertions, dict):
            errors.append(f"{prefix}.assertions must be an object")
        else:
            status = assertions.get("status")
            if status is not None and (not isinstance(status, int) or isinstance(status, bool) or not 100 <= status <= 599):
                errors.append(f"{prefix}.assertions.status must be null or an HTTP status")
            if not isinstance(assertions.get("body_mode"), str) or assertions.get("body_mode") not in {"observe", "json", "text", "empty"}:
                errors.append(f"{prefix}.assertions.body_mode is invalid")
            headers_assertions = assertions.get("headers", {})
            if not isinstance(headers_assertions, dict) or any(not isinstance(k, str) or not isinstance(v, str) for k, v in headers_assertions.items()):
                errors.append(f"{prefix}.assertions.headers must be a string-to-string object")
            side_effect_assertions = assertions.get("side_effects", [])
            if not isinstance(side_effect_assertions, list):
                errors.append(f"{prefix}.assertions.side_effects must be an array")
            else:
                seen_side_effects = set()
                for side_index, side_assertion in enumerate(side_effect_assertions):
                    if not isinstance(side_assertion, dict):
                        errors.append(f"{prefix}.assertions.side_effects[{side_index}] must be an object")
                        continue
                    system, scope, expected_delta = (side_assertion.get("system"), side_assertion.get("scope"),
                                                     side_assertion.get("expected_delta"))
                    if not isinstance(system, str) or system not in {"mysql", "postgresql", "gaussdb", "redis", "elasticsearch", "kafka"}:
                        errors.append(f"{prefix}.assertions.side_effects[{side_index}].system is invalid")
                    if not isinstance(scope, str) or not scope:
                        errors.append(f"{prefix}.assertions.side_effects[{side_index}].scope is required")
                    if not isinstance(expected_delta, dict) or not expected_delta:
                        errors.append(f"{prefix}.assertions.side_effects[{side_index}].expected_delta must be a non-empty object")
                    if isinstance(system, str) and isinstance(scope, str):
                        identity = (system, scope)
                        if identity in seen_side_effects:
                            errors.append(f"{prefix}.assertions.side_effects contains duplicate system/scope")
                        seen_side_effects.add(identity)
            for assertion_key in ("json_equals", "json_types", "json_lengths"):
                value = assertions.get(assertion_key, {})
                if not isinstance(value, dict):
                    errors.append(f"{prefix}.assertions.{assertion_key} must be an object")
                    continue
                for json_path, expected_value in value.items():
                    if not isinstance(json_path, str) or not re.fullmatch(r"\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[\d+\])+", json_path):
                        errors.append(f"{prefix}.assertions.{assertion_key} has invalid JSONPath: {json_path}")
                    if assertion_key == "json_types" and (not isinstance(expected_value, str) or expected_value not in {"object", "array", "string", "number", "integer", "boolean", "null"}):
                        errors.append(f"{prefix}.assertions.json_types has invalid type: {expected_value}")
                    if assertion_key == "json_lengths" and (not isinstance(expected_value, int) or isinstance(expected_value, bool) or expected_value < 0):
                        errors.append(f"{prefix}.assertions.json_lengths values must be non-negative integers")
        comparison = scenario.get("comparison")
        if not isinstance(comparison, dict):
            errors.append(f"{prefix}.comparison must be an object")
        else:
            if not isinstance(comparison.get("mode"), str) or comparison.get("mode") not in MODES:
                errors.append(f"{prefix}.comparison.mode is invalid")
            for key in sorted(set(comparison) - {"mode", "ignore_json_paths"}):
                errors.append(f"{prefix}.comparison contains unsupported field: {key}")
            ignores = comparison.get("ignore_json_paths")
            if not isinstance(ignores, list) or any(
                not isinstance(item, str) or not re.fullmatch(r"\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[\*\])+", item)
                for item in ignores
            ):
                errors.append(f"{prefix}.comparison.ignore_json_paths contains an unsupported JSONPath")
            if comparison.get("mode") == "exact" and ignores:
                errors.append(f"{prefix}: exact mode cannot declare ignored JSON paths")
            if assertions_is_observe(scenario) and comparison.get("mode") not in {"observe", "status_only"}:
                errors.append(f"{prefix}: body_mode=observe requires observe or status_only comparison")
            if not assertions_is_observe(scenario) and comparison.get("mode") in {"observe", "status_only"}:
                errors.append(f"{prefix}: observe/status_only comparison requires body_mode=observe")
        if not isinstance(scenario.get("enabled"), bool):
            errors.append(f"{prefix}.enabled must be boolean")
        if scenario.get("enabled") is True and scenario.get("source") == "UNRESOLVED":
            errors.append(f"{prefix} cannot be enabled while source is UNRESOLVED")
        if scenario.get("enabled") is False and (not isinstance(scenario.get("disabled_reason"), str) or not scenario["disabled_reason"].strip()):
            errors.append(f"{prefix} disabled scenarios must explain disabled_reason")
        unsupported = scenario.get("unsupported_variants", [])
        if not isinstance(unsupported, list) or any(not isinstance(item, str) or not item for item in unsupported):
            errors.append(f"{prefix}.unsupported_variants must be an array of non-empty strings")
        if scenario.get("path_params") is not None and not isinstance(scenario.get("path_params"), dict):
            errors.append(f"{prefix}.path_params must be an object")
        if scenario.get("query") is not None and not isinstance(scenario.get("query"), dict):
            errors.append(f"{prefix}.query must be an object")
        if scenario.get("headers") is not None and not isinstance(scenario.get("headers"), dict):
            errors.append(f"{prefix}.headers must be an object")
        method = scenario.get("method")
        read_only_method = isinstance(method, str) and method in {"GET", "HEAD", "OPTIONS"}
        write_method = isinstance(method, str) and method in {"POST", "PUT", "PATCH", "DELETE"}
        repeat = scenario.get("repeat", 3 if read_only_method else 1)
        if not isinstance(repeat, int) or isinstance(repeat, bool) or repeat < 1 or repeat > 20:
            errors.append(f"{prefix}.repeat must be an integer from 1 to 20")
        elif read_only_method and repeat < 3:
            errors.append(f"{prefix} read-only scenarios require at least 3 repetitions")
        elif write_method and repeat > 1 and scenario.get("repeat_safe") is not True:
            errors.append(f"{prefix} repeated write scenarios require repeat_safe=true")
        path_params = scenario.get("path_params") or {}
        if scenario.get("enabled") is True and isinstance(path_params, dict) and isinstance(scenario.get("path"), str):
            placeholders = set(re.findall(r"\{([^/{}]+)\}", scenario["path"]))
            if placeholders != set(path_params):
                errors.append(f"{prefix}.path_params must match the route template placeholders")
        if "repeat_safe" in scenario and not isinstance(scenario["repeat_safe"], bool):
            errors.append(f"{prefix}.repeat_safe must be boolean")
        if "capture_body_preview" in scenario and not isinstance(scenario["capture_body_preview"], bool):
            errors.append(f"{prefix}.capture_body_preview must be boolean")
        if scenario.get("enabled") is True:
            oracle = scenario.get("oracle_record")
            if not isinstance(oracle, dict):
                errors.append(f"{prefix} enabled scenarios require an approved oracle_record")
            else:
                if oracle.get("behavior_id") != behavior_id:
                    errors.append(f"{prefix}.oracle_record.behavior_id must match behavior_id")
                if oracle.get("source") != scenario.get("source"):
                    errors.append(f"{prefix}.oracle_record.source must match scenario source")
                if oracle.get("approved") is not True:
                    errors.append(f"{prefix}.oracle_record.approved must be true")
                for field in ("fixture_id", "reviewer", "decision_id"):
                    if not isinstance(oracle.get(field), str) or not oracle[field].strip():
                        errors.append(f"{prefix}.oracle_record.{field} is required")
                evidence = oracle.get("evidence")
                if not isinstance(evidence, list) or not evidence or any(not isinstance(item, str) or not item.strip() for item in evidence):
                    errors.append(f"{prefix}.oracle_record.evidence must contain evidence references")
                approved_at = oracle.get("approved_at")
                if isinstance(approved_at, str):
                    try:
                        approved_time = datetime.fromisoformat(approved_at.replace("Z", "+00:00"))
                        if approved_time.tzinfo is None:
                            errors.append(f"{prefix}.oracle_record.approved_at must include a timezone")
                        elif approved_time > datetime.now(timezone.utc):
                            errors.append(f"{prefix}.oracle_record.approved_at cannot be in the future")
                    except ValueError:
                        errors.append(f"{prefix}.oracle_record.approved_at must be ISO-8601")
                else:
                    errors.append(f"{prefix}.oracle_record.approved_at is required")
            fixture_ref = scenario.get("fixture_ref")
            if not isinstance(fixture_ref, str) or not fixture_ref.strip():
                errors.append(f"{prefix} enabled scenarios require fixture_ref")
            else:
                relative = PurePosixPath(fixture_ref)
                fixture_path = (repo_root / fixture_ref).resolve()
                if relative.is_absolute() or ".." in relative.parts or not fixture_ref.startswith("behavior-spec/fixtures/") or repo_root not in fixture_path.parents:
                    errors.append(f"{prefix}.fixture_ref must be a safe path under behavior-spec/fixtures/")
                elif not fixture_path.is_file():
                    errors.append(f"{prefix}.fixture_ref does not exist: {fixture_ref}")
                else:
                    try:
                        fixture = json.loads(fixture_path.read_text(encoding="utf-8"))
                        if (not isinstance(fixture, dict) or fixture.get("schema_version") != "1.0.0"
                                or not isinstance(oracle, dict) or fixture.get("fixture_id") != oracle.get("fixture_id")):
                            errors.append(f"{prefix}.fixture_ref must be a versioned manifest matching oracle_record.fixture_id")
                        if isinstance(fixture, dict) and fixture.get("contains_production_data") is not False:
                            errors.append(f"{prefix}.fixture_ref must explicitly declare contains_production_data=false")
                    except (OSError, UnicodeError, json.JSONDecodeError):
                        errors.append(f"{prefix}.fixture_ref is not valid UTF-8 JSON")
            if isinstance(oracle, dict) and isinstance(oracle.get("decision_id"), str):
                if not re.fullmatch(r"DEC-[A-Z0-9-]+", oracle["decision_id"]):
                    errors.append(f"{prefix}.oracle_record.decision_id must match DEC-[A-Z0-9-]+")
                else:
                    decision_ref = repo_root / "behavior-spec" / "decisions" / (oracle["decision_id"] + ".md")
                    if not decision_ref.is_file():
                        errors.append(f"{prefix}.oracle_record.decision_id has no decision record")
        waiver = scenario.get("waiver")
        if waiver is not None:
            if not isinstance(waiver, dict):
                errors.append(f"{prefix}.waiver must be an object")
            else:
                for field in ("id", "reason", "approved_by", "approved_at", "expires_at"):
                    if not isinstance(waiver.get(field), str) or not waiver[field].strip():
                        errors.append(f"{prefix}.waiver.{field} is required")
                if waiver.get("approved") is not True:
                    errors.append(f"{prefix}.waiver.approved must be true")
                parsed_times = {}
                for field in ("approved_at", "expires_at"):
                    value = waiver.get(field)
                    if isinstance(value, str):
                        try:
                            parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
                            if parsed.tzinfo is None:
                                errors.append(f"{prefix}.waiver.{field} must include a timezone")
                            else:
                                parsed_times[field] = parsed
                        except ValueError:
                            errors.append(f"{prefix}.waiver.{field} must be ISO-8601")
                now = datetime.now(timezone.utc)
                if "approved_at" in parsed_times and parsed_times["approved_at"] > now:
                    errors.append(f"{prefix}.waiver.approved_at cannot be in the future")
                if ("approved_at" in parsed_times and "expires_at" in parsed_times
                        and parsed_times["expires_at"] <= parsed_times["approved_at"]):
                    errors.append(f"{prefix}.waiver.expires_at must be later than approved_at")
    return errors


def route_regex(template: str) -> re.Pattern[str]:
    """Convert /a/{id} to a full-match regex; placeholders match one path segment."""
    parts = re.split(r"(\{[^/{}]+\})", template)
    pattern = "".join(r"[^/]+" if p.startswith("{") and p.endswith("}") else re.escape(p) for p in parts)
    return re.compile("^" + pattern + "$")



def validate_side_effect_metric_map(metrics: Any, where: str, allow_negative: bool = False) -> None:
    allowed = {"count", "row_count", "key_count", "document_count", "message_count",
               "bytes", "digest", "sha256", "keys_digest", "documents_digest",
               "messages_digest", "watermark", "offset", "partition_count",
               "success_count", "failure_count", "exists", "stream_length",
               "index_count", "min_timestamp", "max_timestamp", "before_digest", "after_digest"}
    if not isinstance(metrics, dict):
        raise ValueError(f"{where} must be an aggregate metrics object")
    for key, value in metrics.items():
        if key not in allowed:
            raise ValueError(f"{where} contains forbidden raw field: {key}")
        if key in {"count", "row_count", "key_count", "document_count", "message_count",
                   "bytes", "offset", "partition_count", "success_count", "failure_count",
                   "stream_length", "index_count"}:
            if not isinstance(value, int) or isinstance(value, bool) or (value < 0 and not allow_negative):
                raise ValueError(f"{where}.{key} must be a non-negative integer")
        elif key == "exists":
            if not isinstance(value, bool):
                raise ValueError(f"{where}.exists must be boolean")
        elif key in {"digest", "sha256", "keys_digest", "documents_digest", "messages_digest", "before_digest", "after_digest"}:
            if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
                raise ValueError(f"{where}.{key} must be a SHA-256 digest")
        elif key in {"watermark", "min_timestamp", "max_timestamp"}:
            if not isinstance(value, (str, int)) or isinstance(value, bool):
                raise ValueError(f"{where}.{key} must be a string or integer")


def index_probe(artifact: Any, label: str) -> list[dict[str, Any]]:
    if not isinstance(artifact, dict) or not isinstance(artifact.get("endpoints"), list):
        raise ValueError(f"{label}: artifact must contain an endpoints array")
    if artifact.get("schema_version") is not None and artifact.get("schema_version") != "1.0.0":
        raise ValueError(f"{label}: unsupported probe artifact schema_version")
    if not isinstance(artifact.get("variant"), str) or not artifact["variant"]:
        raise ValueError(f"{label}: artifact variant is required")
    if not isinstance(artifact.get("mode"), str) or artifact.get("mode") not in {"full", "reachability"}:
        raise ValueError(f"{label}: artifact mode is invalid")
    if artifact.get("error"):
        raise ValueError(f"{label}: probe process error: {artifact['error']}")
    rows = []
    for i, row in enumerate(artifact["endpoints"]):
        if not isinstance(row, dict) or not isinstance(row.get("endpoint"), str):
            raise ValueError(f"{label}: endpoints[{i}] has no endpoint path")
        if not isinstance(row.get("status"), int) or isinstance(row.get("status"), bool):
            raise ValueError(f"{label}: endpoints[{i}] has invalid status")
        if not isinstance(row.get("bytes"), int) or isinstance(row.get("bytes"), bool) or row["bytes"] < 0:
            raise ValueError(f"{label}: endpoints[{i}] has invalid bytes")
        if not isinstance(row.get("method", "GET"), str) or row.get("method", "GET") not in METHODS:
            raise ValueError(f"{label}: endpoints[{i}] has invalid method")
        side_effects = row.get("side_effects", [])
        if not isinstance(side_effects, list):
            raise ValueError(f"{label}: endpoints[{i}].side_effects must be an array")
        for side_index, evidence in enumerate(side_effects):
            if (not isinstance(evidence, dict)
                    or not isinstance(evidence.get("system"), str)
                     or evidence.get("system") not in {"mysql", "postgresql", "gaussdb", "redis", "elasticsearch", "kafka"}
                    or not isinstance(evidence.get("scope"), str) or not evidence.get("scope")
                    or not all(key in evidence for key in ("before", "after", "delta"))):
                raise ValueError(f"{label}: endpoints[{i}].side_effects[{side_index}] is malformed")
            for phase in ("before", "after", "delta"):
                validate_side_effect_metric_map(evidence[phase], f"{label}: endpoints[{i}].side_effects[{side_index}].{phase}", allow_negative=(phase == "delta"))
        rows.append(row)
    return rows


def match_probe(scenario: dict[str, Any], rows: list[dict[str, Any]]) -> tuple[dict[str, Any] | None, bool]:
    # Scenario-aware probes can bind an artifact row to a stable behavior_id. This is
    # essential when several query/body variants share the same HTTP route.
    identified = [row for row in rows if row.get("behavior_id") == scenario["behavior_id"]]
    if identified:
        if len(identified) > 1:
            return None, True
        row = identified[0]
        if row.get("method", "GET") != scenario["method"] or not route_regex(scenario["path"]).fullmatch(row["endpoint"]):
            return None, True
        return row, False
    method = scenario["method"]
    matcher = route_regex(scenario["path"])
    matches = [
        row for row in rows
        if row.get("method", "GET") == method and matcher.fullmatch(row["endpoint"])
    ]
    if len(matches) > 1:
        return None, True
    return (matches[0] if matches else None), False


def remove_json_path(value: Any, path: str) -> Any:
    """Support only explicit paths: $.a.b and $.items[*].field."""
    if not re.fullmatch(r"\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[\*\])+", path):
        raise ValueError(f"unsupported JSONPath: {path}")
    tokens = re.findall(r"\.([A-Za-z_][A-Za-z0-9_-]*)|(\[\*\])", path[1:])
    steps = [key if key else "*" for key, wildcard in tokens]
    result = copy.deepcopy(value)

    def walk(node: Any, remaining: list[str]) -> None:
        if not remaining:
            return
        key = remaining[0]
        last = len(remaining) == 1
        if key == "*":
            if isinstance(node, list):
                if last:
                    node.clear()
                else:
                    for child in node:
                        walk(child, remaining[1:])
        elif isinstance(node, dict) and key in node:
            if last:
                node.pop(key, None)
            else:
                walk(node[key], remaining[1:])
    walk(result, steps)
    return result


def semantic_body(row: dict[str, Any], ignores: list[str], expected_mode: str) -> tuple[str, Any]:
    body = row.get("body")
    if not isinstance(body, str):
        raise ValueError("probe artifact does not contain a full response body (use --mode full)")
    if row.get("body_truncated") is True or row.get("bytes") != len(body.encode("utf-8")):
        raise ValueError("captured response body was truncated; semantic comparison is unsafe")
    if body == "":
        value: Any = None
        kind = "empty"
    elif expected_mode == "text":
        value, kind = body, "text"
    else:
        try:
            value = json.loads(body)
            kind = "json"
        except json.JSONDecodeError:
            value, kind = body, "text"
    if expected_mode == "json" and kind != "json":
        raise TypeError("response body violates the JSON body contract")
    if expected_mode == "empty" and kind != "empty":
        raise TypeError("response body violates the empty-body contract")
    if kind == "json":
        for path in ignores:
            value = remove_json_path(value, path)
    return kind, value


def exact_body_equal(left: dict[str, Any], right: dict[str, Any]) -> bool:
    # Full-body hashes are authoritative even when the probe's display body is truncated.
    lh, rh = left.get("sha256_full"), right.get("sha256_full")
    if isinstance(lh, str) and isinstance(rh, str) and lh and rh:
        return lh == rh and left.get("bytes") == right.get("bytes")
    if left.get("body_truncated") or right.get("body_truncated"):
        return False
    return left.get("body", "") == right.get("body", "") and left.get("bytes") == right.get("bytes")



def get_json_path(value: Any, path: str) -> Any:
    if not re.fullmatch(r"\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[\d+\])+", path):
        raise ValueError(f"unsupported assertion JSONPath: {path}")
    tokens = re.findall(r"\.([A-Za-z_][A-Za-z0-9_-]*)|\[(\d+)\]", path[1:])
    current = value
    for key, index in tokens:
        if key:
            if not isinstance(current, dict) or key not in current:
                raise KeyError(path)
            current = current[key]
        else:
            pos = int(index)
            if not isinstance(current, list) or pos >= len(current):
                raise KeyError(path)
            current = current[pos]
    return current


def json_type(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "boolean"
    if isinstance(value, int):
        return "integer"
    if isinstance(value, float):
        return "number"
    if isinstance(value, str):
        return "string"
    if isinstance(value, list):
        return "array"
    if isinstance(value, dict):
        return "object"
    return "unknown"


def expected_body_errors(scenario: dict[str, Any], row: dict[str, Any], side: str) -> list[str]:
    assertions = scenario.get("assertions", {})
    checks = ("json_equals", "json_types", "json_lengths")
    if not any(assertions.get(key) for key in checks):
        return []
    try:
        kind, document = semantic_body(row, [], "json")
    except TypeError as exc:
        return [f"{side}: {exc}"]
    except ValueError as exc:
        return [f"{side}: {exc}"]
    if kind != "json":
        return [f"{side}: JSON assertions require a JSON response body"]
    errors = []
    for path, expected in assertions.get("json_equals", {}).items():
        try:
            actual = get_json_path(document, path)
            if actual != expected or type(actual) is not type(expected):
                errors.append(f"{side}: {path} expected {expected!r}, got {actual!r}")
        except (KeyError, ValueError) as exc:
            errors.append(f"{side}: {path} missing or invalid ({exc})")
    for path, expected in assertions.get("json_types", {}).items():
        try:
            actual = get_json_path(document, path)
            if json_type(actual) != expected:
                errors.append(f"{side}: {path} expected type {expected}, got {json_type(actual)}")
        except (KeyError, ValueError) as exc:
            errors.append(f"{side}: {path} missing or invalid ({exc})")
    for path, expected in assertions.get("json_lengths", {}).items():
        try:
            actual = get_json_path(document, path)
            if not isinstance(actual, (str, list, dict)) or len(actual) != expected:
                errors.append(f"{side}: {path} expected length {expected}")
        except (KeyError, ValueError) as exc:
            errors.append(f"{side}: {path} missing or invalid ({exc})")
    return errors




def expected_header_errors(scenario: dict[str, Any], row: dict[str, Any], side: str) -> list[str]:
    expected = scenario.get("assertions", {}).get("headers", {})
    if not expected:
        return []
    headers = row.get("headers")
    if not isinstance(headers, dict):
        return [f"{side}: response headers were not captured"]
    normalized = {str(key).lower(): str(value) for key, value in headers.items()}
    errors = []
    for key, value in expected.items():
        if normalized.get(key.lower()) != value:
            errors.append(f"{side}: response header {key} expected {value!r}, got {normalized.get(key.lower())!r}")
    return errors


def compare_side_effects(scenario: dict[str, Any], left: dict[str, Any], right: dict[str, Any]) -> tuple[str | None, list[str]]:
    expected = scenario.get("assertions", {}).get("side_effects", [])
    if not expected:
        return None, []
    left_items = left.get("side_effects")
    right_items = right.get("side_effects")
    if not isinstance(left_items, list) or not isinstance(right_items, list):
        return "MISSING_SIDE_EFFECT", ["side-effect evidence array is missing"]
    errors = []
    for rule in expected:
        def find(items: list[dict[str, Any]]) -> dict[str, Any] | None:
            matches = [item for item in items if isinstance(item, dict)
                       and item.get("system") == rule["system"] and item.get("scope") == rule["scope"]]
            return matches[0] if len(matches) == 1 else None
        a, b = find(left_items), find(right_items)
        if a is None or b is None:
            return "MISSING_SIDE_EFFECT", [f"missing or ambiguous {rule['system']} evidence for scope {rule['scope']}"]
        for item in (a, b):
            if not isinstance(item.get("before"), dict) or not isinstance(item.get("after"), dict) or not isinstance(item.get("delta"), dict):
                return "INVALID_ENV", [f"malformed {rule['system']} before/after/delta evidence"]
        baseline_ok = all(a["delta"].get(key) == value for key, value in rule["expected_delta"].items())
        candidate_ok = all(b["delta"].get(key) == value for key, value in rule["expected_delta"].items())
        if not baseline_ok and candidate_ok:
            return "BASELINE_DEFECT", [f"{rule['system']} baseline side effect violates the approved expectation while candidate satisfies it"]
        if a["delta"] != b["delta"]:
            errors.append(f"{rule['system']} delta differs between implementations")
        if not candidate_ok:
            for key, expected_value in rule["expected_delta"].items():
                if b["delta"].get(key) != expected_value:
                    errors.append(f"{rule['system']} candidate delta.{key} does not match the approved expectation")
    return ("DIFF_SIDE_EFFECT", errors) if errors else (None, [])


def stability_verdict(row: dict[str, Any]) -> str | None:
    samples = row.get("stability_samples")
    if not isinstance(samples, list) or len(samples) < 3:
        return "INVALID_ENV"
    normalized = []
    for sample in samples:
        if (not isinstance(sample, dict) or not isinstance(sample.get("status"), int)
                or isinstance(sample.get("status"), bool)
                or not isinstance(sample.get("sha256_full"), str)
                or not re.fullmatch(r"[0-9a-f]{64}", sample["sha256_full"])
                or sample.get("error") is not None and not isinstance(sample.get("error"), str)):
            return "INVALID_ENV"
        normalized.append((sample["status"], sample["sha256_full"], sample.get("error")))
    if len(set(normalized)) != 1:
        return "NONDET"
    if not isinstance(row.get("sha256_full"), str) or not re.fullmatch(r"[0-9a-f]{64}", row["sha256_full"]):
        return "INVALID_ENV"
    if normalized[0] != (row.get("status"), row.get("sha256_full"), row.get("error")):
        return "INVALID_ENV"
    return None

def compare(catalog: dict[str, Any], baseline: dict[str, Any], candidate: dict[str, Any]) -> dict[str, Any]:
    base_rows = index_probe(baseline, "baseline")
    cand_rows = index_probe(candidate, "candidate")
    results = []
    for scenario in catalog.get("scenarios", []):
        if not scenario.get("enabled", False):
            continue
        bid = scenario["behavior_id"]
        left, left_amb = match_probe(scenario, base_rows)
        right, right_amb = match_probe(scenario, cand_rows)
        row: dict[str, Any] = {"behavior_id": bid, "method": scenario["method"], "route_template": scenario["path"]}
        if scenario.get("source") == "UNRESOLVED":
            row.update(verdict="UNRESOLVED", reason="oracle source has not been adjudicated")
        elif candidate.get("variant") in scenario.get("unsupported_variants", []):
            row.update(verdict="UNSUPPORTED", reason=f"candidate variant {candidate.get('variant')} is explicitly unsupported for this behavior")
        elif left_amb or right_amb:
            row.update(verdict="AMBIGUOUS_ROUTE", reason="more than one captured endpoint matches the route template")
        elif left is None or right is None:
            row.update(verdict="MISSING_ROUTE", reason="missing from " + ("baseline" if left is None else "candidate"))
        elif left.get("stable") is False or right.get("stable") is False:
            row.update(verdict="NONDET", reason="one or both probe captures are unstable")
        elif left.get("stable") is not True or right.get("stable") is not True:
            row.update(verdict="INVALID_ENV", reason="probe artifact does not contain an explicit stability result")
        elif stability_verdict(left) == "NONDET" or stability_verdict(right) == "NONDET":
            row.update(verdict="NONDET", reason="stability samples disagree despite the probe stable flag")
        elif stability_verdict(left) == "INVALID_ENV" or stability_verdict(right) == "INVALID_ENV":
            row.update(verdict="INVALID_ENV", reason="at least 3 valid, self-consistent stability samples are required on both variants")
        elif baseline.get("mode") != "full" or candidate.get("mode") != "full":
            row.update(verdict="INVALID_ENV", reason="full response bodies are required; reachability-only captures cannot be compared")
        elif left.get("error") or right.get("error"):
            row.update(verdict="INVALID_ENV", reason="one or both endpoint requests failed at transport level")
        else:
            expected = scenario.get("assertions", {}).get("status")
            baseline_oracle_errors = []
            candidate_oracle_errors = []
            if expected is not None:
                if left["status"] != expected:
                    baseline_oracle_errors.append(f"baseline status expected {expected}, got {left['status']}")
                if right["status"] != expected:
                    candidate_oracle_errors.append(f"candidate status expected {expected}, got {right['status']}")
            baseline_oracle_errors += (expected_body_errors(scenario, left, "baseline")
                                       + expected_header_errors(scenario, left, "baseline"))
            candidate_oracle_errors += (expected_body_errors(scenario, right, "candidate")
                                        + expected_header_errors(scenario, right, "candidate"))
            environment_errors = [message for message in baseline_oracle_errors + candidate_oracle_errors
                                  if "truncated" in message or "not captured" in message
                                  or "does not contain a full response body" in message]
            if environment_errors:
                row.update(verdict="INVALID_ENV", assertion_errors=environment_errors)
            elif baseline_oracle_errors and not candidate_oracle_errors:
                row.update(verdict="BASELINE_DEFECT", assertion_errors=baseline_oracle_errors,
                           reason="baseline violates the approved oracle while candidate satisfies it")
            elif candidate_oracle_errors:
                row.update(verdict="DIFF_EXPECTATION", assertion_errors=candidate_oracle_errors)
            elif left["status"] != right["status"]:
                row.update(verdict="DIFF_STATUS", status=[left["status"], right["status"]])
            else:
                mode = scenario.get("comparison", {}).get("mode", "semantic")
                if mode == "observe":
                    row.update(verdict="UNRESOLVED", reason="observe-only scenario has no approved comparison oracle")
                elif mode == "status_only":
                    row["verdict"] = "PASS_STATUS"
                elif mode == "exact":
                    if exact_body_equal(left, right):
                        row["verdict"] = "PASS_EXACT"
                    else:
                        row.update(verdict="DIFF_BODY", reason="exact comparison requires identical full response bytes")
                else:
                    try:
                        expected_body_mode = scenario.get("assertions", {}).get("body_mode", "json")
                        semantic_body(left, [], expected_body_mode)
                        semantic_body(right, [], expected_body_mode)
                        if exact_body_equal(left, right):
                            row["verdict"] = "PASS_EXACT"
                        else:
                            ignores = scenario.get("comparison", {}).get("ignore_json_paths", [])
                            if semantic_body(left, ignores, expected_body_mode) == semantic_body(right, ignores, expected_body_mode):
                                row["verdict"] = "PASS_SEMANTIC"
                            else:
                                row.update(verdict="DIFF_BODY", reason="response bodies differ after scenario-scoped normalization")
                    except TypeError as exc:
                        row.update(verdict="DIFF_BODY", reason=str(exc))
                    except ValueError as exc:
                        row.update(verdict="INVALID_ENV", reason=str(exc))
        if row.get("verdict") in {"PASS_EXACT", "PASS_SEMANTIC", "BASELINE_DEFECT"} and left is not None and right is not None:
            side_verdict, side_errors = compare_side_effects(scenario, left, right)
            if side_verdict:
                row.update(verdict=side_verdict, side_effect_errors=side_errors)
        if row.get("verdict") in {"DIFF_EXPECTATION", "DIFF_STATUS", "DIFF_BODY", "DIFF_SIDE_EFFECT", "MISSING_ROUTE"}:
            waiver = scenario.get("waiver")
            if waiver:
                expiry = datetime.fromisoformat(waiver["expires_at"].replace("Z", "+00:00"))
                if expiry > datetime.now(timezone.utc):
                    row["waived_verdict"] = row["verdict"]
                    row["waiver_id"] = waiver["id"]
                    row["verdict"] = "WAIVED"
                else:
                    row["waiver_status"] = "expired"
        results.append(row)
    counts = {v: sum(1 for row in results if row["verdict"] == v) for v in sorted(VERDICTS)}
    blocking = sum(n for v, n in counts.items() if v not in {"PASS_EXACT", "PASS_SEMANTIC", "PASS_STATUS", "BASELINE_DEFECT", "WAIVED"})
    return {
        "schema_version": "1.1.0",
        "baseline_variant": baseline.get("variant"),
        "candidate_variant": candidate.get("variant"),
        "scenario_count": len(results),
        "blocking_count": blocking,
        "nonblocking_attention_count": counts.get("BASELINE_DEFECT", 0) + counts.get("WAIVED", 0),
        "counts": counts,
        "results": results,
    }


def coverage(catalog: dict[str, Any]) -> dict[str, Any]:
    scenarios = catalog.get("scenarios", [])
    return {
        "catalog_id": catalog.get("catalog_id"),
        "total": len(scenarios),
        "enabled": sum(1 for s in scenarios if s.get("enabled")),
        "disabled": sum(1 for s in scenarios if not s.get("enabled")),
        "by_method": {m: sum(1 for s in scenarios if s.get("method") == m) for m in sorted(METHODS)},
        "by_source": {s: sum(1 for x in scenarios if x.get("source") == s) for s in sorted(SOURCES)},
        "by_risk": {r: sum(1 for x in scenarios if x.get("risk") == r) for r in sorted(RISKS)},
    }


def write_markdown(report: dict[str, Any], path: str) -> None:
    lines = [
        "# Behavior parity report", "",
        f"- Baseline: {report.get('baseline_variant')}",
        f"- Candidate: {report.get('candidate_variant')}",
        f"- Scenarios compared: {report['scenario_count']}",
        f"- Blocking verdicts: {report['blocking_count']}",
        f"- Non-blocking attention items: {report.get('nonblocking_attention_count', 0)}", "",
        "| Behavior ID | Method | Route template | Verdict | Reason |",
        "| --- | --- | --- | --- | --- |",
    ]
    for row in report["results"]:
        reason = str(row.get("reason", "")).replace("|", "\\|").replace("\n", " ")
        lines.append(f"| {row['behavior_id']} | {row['method']} | {row['route_template']} | {row['verdict']} | {reason} |")
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("validate", "coverage"):
        cmd = sub.add_parser(name)
        cmd.add_argument("--catalog", required=True)
        if name == "coverage":
            cmd.add_argument("--json-out")
            cmd.add_argument("--md-out")
    artifact_cmd = sub.add_parser("validate-artifact")
    artifact_cmd.add_argument("--artifact", required=True)
    run = sub.add_parser("compare")
    run.add_argument("--catalog", required=True)
    run.add_argument("--baseline", required=True)
    run.add_argument("--candidate", required=True)
    run.add_argument("--json-out", required=True)
    run.add_argument("--md-out", required=True)
    args = parser.parse_args()
    try:
        if args.command == "validate-artifact":
            artifact = load_json(args.artifact)
            rows = index_probe(artifact, args.artifact)
            print(f"ARTIFACT_OK variant={artifact['variant']} mode={artifact['mode']} endpoints={len(rows)}")
            return 0
        catalog = load_json(args.catalog)
        errors = validate_catalog(catalog)
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        if args.command == "validate":
            print(f"CATALOG_OK scenarios={len(catalog['scenarios'])}")
            return 0
        if args.command == "coverage":
            result = coverage(catalog)
            rendered = json.dumps(result, ensure_ascii=False, indent=2)
            print(rendered)
            if args.json_out:
                Path(args.json_out).parent.mkdir(parents=True, exist_ok=True)
                Path(args.json_out).write_text(rendered + "\n", encoding="utf-8")
            if args.md_out:
                lines = ["# Behavior catalog coverage", "", f"- Total: {result['total']}",
                         f"- Enabled: {result['enabled']}", f"- Disabled: {result['disabled']}", "",
                         "| Dimension | Counts |", "| --- | --- |"]
                for key in ("by_method", "by_source", "by_risk"):
                    lines.append(f"| {key} | " + ", ".join(f"{k}={v}" for k, v in result[key].items()) + " |")
                Path(args.md_out).parent.mkdir(parents=True, exist_ok=True)
                Path(args.md_out).write_text("\n".join(lines) + "\n", encoding="utf-8")
            return 0
        baseline, candidate = load_json(args.baseline), load_json(args.candidate)
        report = compare(catalog, baseline, candidate)
        Path(args.json_out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.json_out).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        write_markdown(report, args.md_out)
        print(f"COMPARE scenarios={report['scenario_count']} blocking={report['blocking_count']}")
        if report["scenario_count"] == 0:
            print("ERROR: no enabled scenarios; refusing an empty green comparison", file=sys.stderr)
            return 3
        return 1 if report["blocking_count"] else 0
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
