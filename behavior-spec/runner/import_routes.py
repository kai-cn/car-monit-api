#!/usr/bin/env python3
"""Generate the route-level behavior inventory from the checked-in golden contract."""
from __future__ import annotations
import argparse
import json
import sys
from pathlib import Path
from typing import Any


def build_catalog(contract: dict[str, Any]) -> dict[str, Any]:
    endpoints = contract.get("endpoints")
    if not isinstance(endpoints, list):
        raise ValueError("route contract must contain an endpoints array")
    scenarios = []
    for index, endpoint in enumerate(endpoints, 1):
        if not isinstance(endpoint, dict):
            raise ValueError(f"endpoints[{index - 1}] must be an object")
        method, path, kind = endpoint.get("method"), endpoint.get("path"), endpoint.get("kind")
        if method not in {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}:
            raise ValueError(f"invalid method at endpoints[{index - 1}]")
        if not isinstance(path, str) or not path.startswith("/"):
            raise ValueError(f"invalid path at endpoints[{index - 1}]")
        if not isinstance(kind, str) or not kind:
            raise ValueError(f"missing kind at endpoints[{index - 1}]")
        if any(s["path"] == path and s["method"] == method for s in scenarios):
            raise ValueError(f"duplicate method/path in route contract: {method} {path}")
        if path.startswith("/api/v1/large"):
            domain = "large-api"
        elif path.startswith("/api/v1/unified"):
            domain = "unified-api"
        elif path.startswith("/progressive"):
            domain = "progressive-api"
        elif path.startswith("/base/sysutil"):
            domain = "system-utility"
        elif path.startswith("/base/") or path.startswith("/manager/"):
            domain = "base-data"
        else:
            domain = "diagnostics"
        write_method = method not in {"GET", "HEAD", "OPTIONS"}
        scenarios.append({
            "behavior_id": f"ROUTE-{index:03d}",
            "domain": domain,
            "title": f"{method} {path}",
            "description": f"Route-contract scenario imported from car-monit-api-cpp/contracts/endpoints.golden.json (kind={kind}). This is route inventory, not an approved behavior oracle.",
            "method": method,
            "path": path,
            "risk": "high" if write_method else "medium",
            "source": "UNRESOLVED",
            "assertions": {"status": None, "body_mode": "observe"},
            "comparison": {"mode": "observe", "ignore_json_paths": []},
            "enabled": False,
            "disabled_reason": (
                "Write-capable route is inventoried only; requires isolated data, explicit approval and side-effect assertions."
                if write_method else
                "Read-only route is inventoried; enable only after safe fixture, auth and expected behavior are reviewed."
            ),
            "contract_kind": kind,
        })
    return {
        "schema_version": "1.1.0",
        "catalog_id": "car-monit-api.behavior",
        "description": f"{len(scenarios)} route scenarios generated from the checked-in golden route contract. All are intentionally disabled until oracle and safe fixture review.",
        "source_contract": "car-monit-api-cpp/contracts/endpoints.golden.json",
        "scenarios": scenarios,
    }


def render(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, indent=2) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--contract", required=True)
    ap.add_argument("--output", required=True)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    try:
        contract = json.loads(Path(args.contract).read_text(encoding="utf-8"))
        expected_obj = build_catalog(contract)
        expected = render(expected_obj)
        output = Path(args.output)
        if args.check:
            try:
                actual_obj = json.loads(output.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, json.JSONDecodeError):
                actual_obj = None
            if actual_obj != expected_obj:
                print(f"DRIFT: {args.output} differs from {args.contract}", file=sys.stderr)
                return 1
            print(f"ROUTE_CATALOG_OK scenarios={len(expected_obj['scenarios'])}")
            return 0
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(expected, encoding="utf-8")
        print(f"ROUTE_CATALOG_WRITTEN scenarios={len(build_catalog(contract)['scenarios'])}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
