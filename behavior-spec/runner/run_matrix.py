#!/usr/bin/env python3
"""Run a configured isolated cross-language behavior matrix and compare all pairs."""
from __future__ import annotations

import argparse
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent


def load_module(name: str, filename: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    module = importlib.util.module_from_spec(spec)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load runner module: {filename}")
    spec.loader.exec_module(module)
    return module


matrix_probe = load_module("matrix_probe", "matrix_probe.py")
matrix_compare = load_module("matrix_compare", "matrix_compare.py")


def run(catalog: dict[str, Any], target_config: dict[str, Any], out_dir: str,
        allow_remote: bool = False, allow_write: bool = False,
        allow_write_repeat: bool = False, allow_response_preview: bool = False,
        timeout: float = 20, body_limit: int = 6000) -> dict[str, Any]:
    errors = matrix_probe.behavior_compare.validate_catalog(catalog)
    if errors:
        raise ValueError("invalid behavior catalog: " + "; ".join(errors))
    errors = matrix_probe.validate_targets(target_config)
    if errors:
        raise ValueError("invalid target matrix: " + "; ".join(errors))
    output = Path(out_dir)
    output.mkdir(parents=True, exist_ok=True)
    probe_summary = matrix_probe.run_matrix(
        catalog, target_config["targets"], str(output / "probes"),
        allow_remote=allow_remote, allow_write=allow_write,
        allow_write_repeat=allow_write_repeat, allow_response_preview=allow_response_preview,
        timeout=timeout, body_limit=body_limit,
    )
    report: dict[str, Any] = {
        "schema_version": "1.0.0",
        "probe_complete": probe_summary["complete"],
        "probe_summary": probe_summary,
        "comparison": None,
    }
    if not probe_summary["complete"]:
        (output / "matrix-run.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        return report
    artifacts = [(item["variant"], item["artifact"]) for item in probe_summary["results"]]
    comparison = matrix_compare.run_matrix(catalog, artifacts)
    report["comparison"] = comparison
    (output / "matrix-run.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (output / "matrix-report.json").write_text(
        json.dumps(comparison, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    lines = [
        "# Cross-language behavior matrix", "",
        f"- Variants: {comparison['variant_count']}",
        f"- Directed comparisons: {comparison['pair_count']}",
        f"- Blocking verdicts: {comparison['blocking_count']}", "",
        "| Baseline | Candidate | Scenarios | Blocking |",
        "| --- | --- | ---: | ---: |",
    ]
    for pair in comparison["pairs"]:
        lines.append(f"| {pair['baseline']} | {pair['candidate']} | {pair['scenario_count']} | {pair['blocking_count']} |")
    (output / "matrix-report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", required=True)
    parser.add_argument("--targets", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--allow-remote", action="store_true")
    parser.add_argument("--allow-write", action="store_true")
    parser.add_argument("--allow-write-repeat", action="store_true")
    parser.add_argument("--allow-response-preview", action="store_true")
    parser.add_argument("--timeout", type=float, default=20)
    parser.add_argument("--body-limit", type=int, default=6000)
    args = parser.parse_args()
    try:
        catalog = matrix_probe.load_json(args.catalog)
        targets = matrix_probe.load_json(args.targets)
        if args.timeout <= 0 or args.body_limit <= 0:
            raise ValueError("--timeout and --body-limit must be positive")
        if args.allow_write_repeat and not args.allow_write:
            raise ValueError("--allow-write-repeat requires --allow-write")
        report = run(catalog, targets, args.out_dir, args.allow_remote,
                     args.allow_write, args.allow_write_repeat, args.allow_response_preview,
                     args.timeout, args.body_limit)
        if not report["probe_complete"]:
            print("MATRIX_RUN incomplete; inspect matrix-run.json", file=sys.stderr)
            return 1
        comparison = report["comparison"]
        print(f"MATRIX_RUN variants={comparison['variant_count']} pairs={comparison['pair_count']} blocking={comparison['blocking_count']}")
        return 0 if comparison["blocking_count"] == 0 else 1
    except (OSError, UnicodeError, ValueError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
