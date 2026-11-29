#!/usr/bin/env python3
"""Pairwise cross-language comparison for artifacts produced by matrix_probe.py."""
from __future__ import annotations

import argparse
import importlib.util
import json
import sys
from itertools import permutations
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("behavior_compare", ROOT / "behavior_compare.py")
behavior_compare = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(behavior_compare)


def parse_artifact_arg(value: str) -> tuple[str, str]:
    if "=" not in value:
        raise ValueError("artifact must use VARIANT=PATH syntax")
    variant, path = value.split("=", 1)
    if not variant or not path:
        raise ValueError("artifact must use non-empty VARIANT=PATH")
    return variant, path


def run_matrix(catalog: dict[str, Any], artifacts: list[tuple[str, str]]) -> dict[str, Any]:
    catalog_errors = behavior_compare.validate_catalog(catalog)
    if catalog_errors:
        raise ValueError("; ".join(catalog_errors))
    if not any(s.get("enabled") is True for s in catalog.get("scenarios", [])):
        raise ValueError("catalog has zero enabled scenarios; refusing an empty green comparison")
    if len(artifacts) < 2:
        raise ValueError("at least two artifacts are required")
    variants = [variant for variant, _ in artifacts]
    if len(set(variants)) != len(variants):
        raise ValueError("artifact variants must be unique")
    loaded = {}
    for variant, path in artifacts:
        artifact = behavior_compare.load_json(path)
        if not isinstance(artifact, dict) or artifact.get("variant") != variant:
            raise ValueError(f"{variant}: artifact variant does not match CLI label")
        loaded[variant] = artifact
    pairs = []
    for baseline_name, candidate_name in permutations(sorted(loaded), 2):
        report = behavior_compare.compare(catalog, loaded[baseline_name], loaded[candidate_name])
        pairs.append({
            "baseline": baseline_name, "candidate": candidate_name,
            "scenario_count": report["scenario_count"],
            "blocking_count": report["blocking_count"],
            "counts": report["counts"], "results": report["results"],
        })
    blocking = sum(pair["blocking_count"] for pair in pairs)
    return {
        "schema_version": "1.0.0", "variant_count": len(loaded),
        "pair_count": len(pairs), "blocking_count": blocking,
        "pairs": pairs,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", required=True)
    parser.add_argument("--artifact", action="append", required=True,
                         help="VARIANT=PATH; provide at least two")
    parser.add_argument("--json-out", required=True)
    parser.add_argument("--md-out", required=True)
    args = parser.parse_args()
    try:
        catalog = behavior_compare.load_json(args.catalog)
        errors = behavior_compare.validate_catalog(catalog)
        if errors:
            raise ValueError("; ".join(errors))
        artifacts = [parse_artifact_arg(value) for value in args.artifact]
        report = run_matrix(catalog, artifacts)
        Path(args.json_out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.md_out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.json_out).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        lines = ["# Cross-language behavior matrix", "",
                 f"- Variants: {report['variant_count']}",
                 f"- Directed comparisons: {report['pair_count']}",
                 f"- Blocking verdicts: {report['blocking_count']}", "",
                 "| Baseline | Candidate | Scenarios | Blocking |",
                 "| --- | --- | ---: | ---: |"]
        for pair in report["pairs"]:
            lines.append(f"| {pair['baseline']} | {pair['candidate']} | {pair['scenario_count']} | {pair['blocking_count']} |")
        Path(args.md_out).write_text("\n".join(lines) + "\n", encoding="utf-8")
        print(f"MATRIX_COMPARE variants={report['variant_count']} pairs={report['pair_count']} blocking={report['blocking_count']}")
        return 0 if report["blocking_count"] == 0 else 1
    except (OSError, UnicodeError, ValueError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
