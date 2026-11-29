#!/usr/bin/env python3
"""Import historical parity case metadata while dropping all fixture values and payloads."""
from __future__ import annotations
import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any


def route_pattern(template: str) -> re.Pattern[str]:
    parts = re.split(r"(\{[^/{}]+\})", template)
    return re.compile("^" + "".join("[^/]+" if p.startswith("{") and p.endswith("}") else re.escape(p) for p in parts) + "$")


def build_inventory(cases: list[dict[str, Any]], contract: dict[str, Any]) -> dict[str, Any]:
    routes = contract.get("endpoints", [])
    if not isinstance(cases, list) or not isinstance(routes, list):
        raise ValueError("cases and contract endpoints must be arrays")
    seeds = []
    for index, case in enumerate(cases, 1):
        if not isinstance(case, dict):
            raise ValueError(f"cases[{index - 1}] must be an object")
        method, path = case.get("method"), case.get("path")
        if method not in {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}:
            raise ValueError(f"invalid method at cases[{index - 1}]")
        if not isinstance(path, str) or not path.startswith("/"):
            raise ValueError(f"invalid path at cases[{index - 1}]")
        matched = next((r for r in routes if r.get("path") == path), None)
        if matched is None:
            matched = next((r for r in routes if route_pattern(r["path"]).fullmatch(path)), None)
        route = matched["path"] if matched else path
        params = case.get("params")
        if params is not None and not isinstance(params, dict):
            raise ValueError(f"cases[{index - 1}].params must be an object or null")
        body = case.get("body")
        if body is None:
            body_type = "none"
        elif isinstance(body, list):
            body_type = "array"
        elif isinstance(body, dict):
            body_type = "object"
        elif isinstance(body, bool):
            body_type = "boolean"
        elif isinstance(body, (int, float)):
            body_type = "number"
        elif isinstance(body, str):
            body_type = "string"
        else:
            body_type = "unknown"
        group = case.get("group", "ungrouped")
        case_id = case.get("id", f"case-{index:03d}")
        seeds.append({
            "seed_id": f"HIST-{index:03d}",
            "historical_case_id": str(case_id),
            "group": str(group),
            "title": f"Historical parity case {index:03d} ({group})",
            "method": method,
            "path": route,
            "route_contract_match": matched is not None,
            "method_matches_contract": matched.get("method") == method if matched else None,
            "query_parameter_names": sorted(str(k) for k in (params or {}).keys()),
            "body_present": body is not None,
            "body_type": body_type,
            "risk": "medium" if method in {"GET", "HEAD", "OPTIONS"} else "high",
            "source": "UNRESOLVED",
            "enabled": False,
            "disabled_reason": "Metadata-only import. Fixture values were deliberately excluded; create synthetic isolated fixtures and approve an oracle before execution."
        })
    return {
        "schema_version": "1.0.0",
        "source": "car-monit-api-go/docs/parity-2026-11-02/tools/cases.json",
        "source_case_count": len(seeds),
        "privacy_note": "No historical parameter values, request bodies, response bodies, real identifiers, IP addresses, license plates or personal data are copied into this inventory.",
        "cases": seeds,
    }


def render(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, indent=2) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--cases", required=True)
    ap.add_argument("--contract", required=True)
    ap.add_argument("--output", required=True)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    try:
        cases = json.loads(Path(args.cases).read_text(encoding="utf-8"))
        contract = json.loads(Path(args.contract).read_text(encoding="utf-8"))
        expected_obj = build_inventory(cases, contract)
        expected = render(expected_obj)
        output = Path(args.output)
        if args.check:
            try:
                actual_obj = json.loads(output.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, json.JSONDecodeError):
                actual_obj = None
            if actual_obj != expected_obj:
                print(f"DRIFT: {args.output} differs from historical case source", file=sys.stderr)
                if isinstance(actual_obj, dict):
                    for key in sorted(set(actual_obj) | set(expected_obj)):
                        if key == "cases":
                            actual_cases = actual_obj.get("cases", [])
                            expected_cases = expected_obj.get("cases", [])
                            for index, (actual_case, expected_case) in enumerate(zip(actual_cases, expected_cases)):
                                changed = [field for field in sorted(set(actual_case) | set(expected_case))
                                           if actual_case.get(field) != expected_case.get(field)]
                                if changed:
                                    print(f"DIFF case_index={index} fields={','.join(changed)}", file=sys.stderr)
                                    if index >= 10:
                                        break
                            if len(actual_cases) != len(expected_cases):
                                print(f"DIFF case_count actual={len(actual_cases)} expected={len(expected_cases)}", file=sys.stderr)
                        elif actual_obj.get(key) != expected_obj.get(key):
                            print(f"DIFF top_level_field={key}", file=sys.stderr)
                return 1
            print(f"HISTORICAL_SEEDS_OK cases={len(cases)}")
            return 0
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(expected, encoding="utf-8")
        print(f"HISTORICAL_SEEDS_WRITTEN cases={len(cases)}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
