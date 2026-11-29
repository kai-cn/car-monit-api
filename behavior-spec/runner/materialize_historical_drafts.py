#!/usr/bin/env python3
"""将历史对拍元数据转换为待补 Fixture 的请求草案；不生成可直接执行的场景。"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

METHODS = {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}
PLACEHOLDER = re.compile(r"\{([^/{}]+)\}")


def env_name(seed_id: str, kind: str, field: str) -> str:
    """生成不包含历史参数值的 Fixture 环境变量名。"""
    suffix = re.sub(r"[^A-Za-z0-9]+", "_", field).strip("_").upper()
    suffix = suffix or "VALUE"
    return f"BEHAVIOR_SPEC_FIXTURE_{seed_id.replace('-', '_')}_{kind}_{suffix}"


def build_drafts(inventory: dict[str, Any]) -> dict[str, Any]:
    """按契约映射状态生成请求草案，并显式保留不可执行原因。"""
    if not isinstance(inventory, dict) or not isinstance(inventory.get("cases"), list):
        raise ValueError("historical inventory must contain a cases array")

    drafts: list[dict[str, Any]] = []
    seen: set[str] = set()
    for index, seed in enumerate(inventory["cases"], 1):
        if not isinstance(seed, dict):
            raise ValueError(f"cases[{index - 1}] must be an object")
        seed_id = seed.get("seed_id")
        method = seed.get("method")
        path = seed.get("path")
        if not isinstance(seed_id, str) or not re.fullmatch(r"HIST-[0-9]{3,}", seed_id):
            raise ValueError(f"cases[{index - 1}].seed_id is invalid")
        if seed_id in seen:
            raise ValueError(f"duplicate seed_id: {seed_id}")
        seen.add(seed_id)
        if method not in METHODS:
            raise ValueError(f"{seed_id}: unsupported HTTP method")
        if not isinstance(path, str) or not path.startswith("/") or "?" in path or "#" in path:
            raise ValueError(f"{seed_id}: path must be a route template")

        route_match = seed.get("route_contract_match") is True
        method_match = seed.get("method_matches_contract") is True
        query_names = seed.get("query_parameter_names", [])
        if not isinstance(query_names, list) or any(not isinstance(name, str) or not name for name in query_names):
            raise ValueError(f"{seed_id}: query_parameter_names must be non-empty strings")

        reasons: list[str] = []
        if not route_match:
            status = "ROUTE_UNMAPPED"
            reasons.append("No route template matched the historical path; manual route review is required.")
        elif not method_match:
            status = "METHOD_MISMATCH"
            reasons.append("Historical HTTP method differs from the route contract; do not probe until the mismatch is explained.")
        else:
            status = "FIXTURE_REQUIRED"

        path_names = PLACEHOLDER.findall(path)
        if any(not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name) for name in path_names):
            raise ValueError(f"{seed_id}: path placeholder names must be simple identifiers")

        def bindings(kind: str, names: list[str]) -> dict[str, Any]:
            result: dict[str, Any] = {}
            used_env_names: set[str] = set()
            for name in names:
                reference = env_name(seed_id, kind, name)
                if reference in used_env_names:
                    raise ValueError(f"{seed_id}: {kind} field names collide after environment-variable normalization")
                used_env_names.add(reference)
                result[name] = {"$env": reference}
            return result

        path_params = bindings("PATH", path_names)
        query = bindings("QUERY", sorted(set(query_names)))
        unresolved: list[str] = []
        if path_params:
            unresolved.append("path_params")
        if query:
            unresolved.append("query_value_types")
        if seed.get("body_present") is True:
            unresolved.append("body")
            reasons.append("Historical body values were intentionally discarded; create a typed synthetic body fixture.")
        if query:
            reasons.append("Query values and their original types were discarded; provide synthetic typed values in an isolated fixture.")
        if path_params:
            reasons.append("Path parameter values were discarded; provide synthetic identifiers in an isolated fixture.")
        if not reasons:
            reasons.append("No request values or approved Oracle are available; fixture and behavior review are required.")

        request_template = {
            "method": method,
            "path": path,
            "path_params": path_params,
            "query": query,
            "body_present_in_history": seed.get("body_present") is True,
            "historical_body_type": seed.get("body_type", "none"),
        }
        drafts.append({
            "behavior_id": seed_id,
            "historical_case_id": seed.get("historical_case_id"),
            "group": seed.get("group", "ungrouped"),
            "title": seed.get("title", seed_id),
            "risk": seed.get("risk", "medium"),
            "route_review": status,
            "request_template": request_template,
            "unresolved_fixture_fields": unresolved,
            "execution_ready": False,
            "enabled": False,
            "source": "UNRESOLVED",
            "disabled_reason": "Draft only. This file is not an approved scenario catalog and must never be passed to a live runner.",
            "review_notes": reasons,
        })

    counts: dict[str, int] = {}
    for draft in drafts:
        status = draft["route_review"]
        counts[status] = counts.get(status, 0) + 1
    return {
        "schema_version": "1.0.0",
        "catalog_id": "car-monit-api.historical-execution-drafts",
        "status": "DRAFT_NOT_EXECUTABLE",
        "source_inventory": "behavior-spec/catalog/historical-case-seeds.json",
        "privacy_note": "Contains only historical case metadata and synthetic environment-variable names; no historical request values or response payloads.",
        "summary": {"total": len(drafts), "by_route_review": counts},
        "scenarios": drafts,
    }


def render(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, indent=2) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        inventory = json.loads(Path(args.inventory).read_text(encoding="utf-8"))
        expected = build_drafts(inventory)
        output = Path(args.output)
        if args.check:
            try:
                actual = json.loads(output.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, json.JSONDecodeError):
                actual = None
            if actual != expected:
                print(f"DRIFT: {args.output} differs from historical inventory", file=sys.stderr)
                return 1
            print(f"HISTORICAL_DRAFTS_OK scenarios={len(expected['scenarios'])}")
            return 0
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(render(expected), encoding="utf-8")
        print(f"HISTORICAL_DRAFTS_WRITTEN scenarios={len(expected['scenarios'])}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
