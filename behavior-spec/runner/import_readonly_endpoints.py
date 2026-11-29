#!/usr/bin/env python3
"""Map the existing GET-only parity endpoint list to golden route templates.

Concrete path identifiers are deliberately discarded; only route templates and line IDs
are retained in the generated inventory.
"""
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


def classify(path: str) -> str:
    if path.endswith("/listToExport"):
        return "export"
    if path.endswith("/listAll"):
        return "listAll"
    if path.endswith("/list"):
        return "list"
    return "detail"


def build_inventory(endpoint_text: str, contract: dict[str, Any]) -> dict[str, Any]:
    routes = contract.get("endpoints", [])
    if not isinstance(routes, list):
        raise ValueError("contract endpoints must be an array")
    get_routes = []
    for index, route in enumerate(routes, 1):
        if isinstance(route, dict) and route.get("method") == "GET" and isinstance(route.get("path"), str):
            get_routes.append((f"ROUTE-{index:03d}", route["path"], route_pattern(route["path"])))
    paths = [line.strip() for line in endpoint_text.splitlines() if line.strip() and not line.lstrip().startswith("#")]
    seeds = []
    for line_no, concrete_path in enumerate(paths, 1):
        exact_matches = [(behavior_id, template) for behavior_id, template, _pattern in get_routes
                         if template == concrete_path]
        matches = exact_matches or [(behavior_id, template) for behavior_id, template, pattern in get_routes
                                     if pattern.fullmatch(concrete_path)]
        if len(matches) != 1:
            raise ValueError(f"read-only source line {line_no} maps to {len(matches)} GET route templates")
        behavior_id, template = matches[0]
        kind = classify(concrete_path)
        seeds.append({
            "seed_id": f"READONLY-{line_no:03d}",
            "behavior_id": behavior_id,
            "method": "GET",
            "route_template": template,
            "request_kind": kind,
            "risk": "medium" if kind == "export" else "low",
            "source": "LEGACY_READ_ONLY_PROBE_LIST",
            "enabled": False,
            "oracle_status": "UNRESOLVED",
            "disabled_reason": "Read-only route inventory only. Add synthetic fixture and approved response oracle before execution."
        })
    return {
        "schema_version": "1.0.0",
        "source": "scripts/v3/ops/parity/endpoints/api-read-only.txt",
        "source_line_count": len(paths),
        "matched_count": len(seeds),
        "unique_route_count": len({item["route_template"] for item in seeds}),
        "privacy_note": "Concrete path parameter values are not copied; only golden route templates and stable source line IDs are retained.",
        "seeds": seeds,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--endpoints", required=True)
    ap.add_argument("--contract", required=True)
    ap.add_argument("--output", required=True)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    try:
        endpoint_text = Path(args.endpoints).read_text(encoding="utf-8")
        contract = json.loads(Path(args.contract).read_text(encoding="utf-8"))
        expected = build_inventory(endpoint_text, contract)
        output = Path(args.output)
        if args.check:
            try:
                actual = json.loads(output.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, json.JSONDecodeError):
                actual = None
            if actual != expected:
                print(f"DRIFT: {args.output} differs from read-only endpoint source", file=sys.stderr)
                return 1
            print(f"READONLY_INVENTORY_OK seeds={expected['matched_count']} unique_routes={expected['unique_route_count']}")
            return 0
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(expected, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"READONLY_INVENTORY_WRITTEN seeds={expected['matched_count']}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
