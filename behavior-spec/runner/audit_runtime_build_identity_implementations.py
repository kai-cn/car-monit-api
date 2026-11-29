#!/usr/bin/env python3
"""核验固定 backend 源码中的运行时构建身份端点实现状态。"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path, PurePosixPath
from typing import Any

EXPECTED_VARIANTS = {"java", "python", "go", "rust", "cpp", "kotlin", "csharp"}
ALLOWED_STATUSES = {"IMPLEMENTED", "PENDING_IMPLEMENTATION", "SOURCE_NOT_PRESENT"}


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def safe_source_path(value: Any) -> bool:
    if not isinstance(value, str) or not value or "\\" in value:
        return False
    path = PurePosixPath(value)
    return not path.is_absolute() and ".." not in path.parts


def audit_implementation_matrix(
    manifest: dict[str, Any], backend_root: Path, source_revision: str
) -> dict[str, Any]:
    errors: list[str] = []
    if manifest.get("schema_version") != "1.0.0":
        errors.append("implementation matrix schema_version must be 1.0.0")
    if manifest.get("report_id") != "car-monit-api.runtime-build-identity-implementation-matrix":
        errors.append("implementation matrix report_id is invalid")
    if manifest.get("source_repository") != "kai-cn/car-monit-backend":
        errors.append("implementation matrix source_repository is invalid")
    entries = manifest.get("implementations")
    if not isinstance(entries, list):
        raise ValueError("implementation matrix must contain an implementations array")
    by_variant: dict[str, dict[str, Any]] = {}
    for entry in entries:
        if not isinstance(entry, dict):
            errors.append("implementation entry must be an object")
            continue
        variant = entry.get("variant")
        if not isinstance(variant, str) or variant in by_variant:
            errors.append("implementation variants must be unique non-empty strings")
            continue
        by_variant[variant] = entry
    if set(by_variant) != EXPECTED_VARIANTS:
        errors.append("implementation matrix must define exactly the seven supported variants")

    results: list[dict[str, Any]] = []
    for variant in sorted(EXPECTED_VARIANTS):
        entry = by_variant.get(variant)
        if entry is None:
            continue
        status = entry.get("status")
        if status not in ALLOWED_STATUSES:
            errors.append(f"{variant}: implementation status is invalid")
            continue
        files = entry.get("source_files")
        markers = entry.get("required_markers")
        if not isinstance(files, list) or not isinstance(markers, list):
            errors.append(f"{variant}: source_files and required_markers must be arrays")
            continue
        if status == "SOURCE_NOT_PRESENT" and files:
            errors.append(f"{variant}: SOURCE_NOT_PRESENT must not claim source files")
        if status != "SOURCE_NOT_PRESENT" and not files:
            errors.append(f"{variant}: source-backed status requires source_files")
        resolved: dict[str, str] = {}
        for path in files:
            if not safe_source_path(path):
                errors.append(f"{variant}: unsafe source path")
                continue
            full = (backend_root / path).resolve()
            if backend_root.resolve() not in full.parents or not full.is_file():
                errors.append(f"{variant}: declared source file is missing: {path}")
                continue
            try:
                resolved[path] = full.read_text(encoding="utf-8")
            except (OSError, UnicodeError):
                errors.append(f"{variant}: declared source file cannot be read: {path}")
        checked_markers = 0
        for marker in markers:
            if not isinstance(marker, str) or "|" not in marker:
                errors.append(f"{variant}: required marker must use path|literal format")
                continue
            path, literal = marker.split("|", 1)
            if path not in resolved:
                errors.append(f"{variant}: marker references an undeclared source file")
                continue
            if not literal or literal not in resolved[path]:
                errors.append(f"{variant}: required implementation marker is missing")
            else:
                checked_markers += 1
        if status == "IMPLEMENTED" and (not markers or checked_markers != len(markers)):
            errors.append(f"{variant}: IMPLEMENTED requires all source markers to pass")
        results.append({
            "variant": variant,
            "status": status,
            "source_file_count": len(files),
            "required_marker_count": len(markers),
            "verified_marker_count": checked_markers,
        })

    counts = {
        status: sum(item["status"] == status for item in results)
        for status in sorted(ALLOWED_STATUSES)
    }
    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.runtime-build-identity-implementation-audit",
        "source_repository": manifest.get("source_repository"),
        "source_revision": source_revision,
        "status": "VALID" if not errors else "INVALID",
        "summary": {
            "variants_total": len(results),
            "implemented": counts["IMPLEMENTED"],
            "pending_implementation": counts["PENDING_IMPLEMENTATION"],
            "source_not_present": counts["SOURCE_NOT_PRESENT"],
        },
        "implementations": results,
        "errors": errors,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend-root", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        report = audit_implementation_matrix(
            load_json(args.manifest), Path(args.backend_root), args.source_revision
        )
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(
            "RUNTIME_BUILD_IDENTITY_IMPLEMENTATION "
            f"{report['status']} implemented={report['summary']['implemented']} "
            f"pending={report['summary']['pending_implementation']} "
            f"source_not_present={report['summary']['source_not_present']}"
        )
        if report["errors"]:
            for error in report["errors"]:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        return 0
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
