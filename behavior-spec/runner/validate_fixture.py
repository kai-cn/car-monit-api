#!/usr/bin/env python3
"""Validate a synthetic fixture manifest and optional setup/teardown script hashes.

This validator never executes fixture scripts or connects to any datastore.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path, PurePosixPath
from typing import Any

SYSTEMS = {"http", "mysql", "postgresql", "gaussdb", "redis", "elasticsearch", "kafka"}
FIXTURE_ID = re.compile(r"^[a-z0-9][a-z0-9-]{2,63}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")


def load_manifest(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read fixture manifest: {exc}") from exc


def safe_script_path(value: Any, repo_root: Path, field: str) -> Path:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{field} must be a non-empty relative path")
    relative = PurePosixPath(value)
    candidate = (repo_root / value).resolve()
    fixture_root = (repo_root / "behavior-spec" / "fixtures").resolve()
    if relative.is_absolute() or ".." in relative.parts or fixture_root not in candidate.parents:
        raise ValueError(f"{field} must resolve under behavior-spec/fixtures/")
    if not candidate.is_file():
        raise ValueError(f"{field} does not exist: {value}")
    return candidate


def validate_manifest(manifest: Any, repo_root: Path) -> list[str]:
    errors: list[str] = []
    if not isinstance(manifest, dict):
        return ["fixture manifest must be a JSON object"]
    allowed = {
        "schema_version", "fixture_id", "environment", "systems", "namespace",
        "setup", "teardown", "setup_sha256", "teardown_sha256", "replay_safe",
        "concurrency_safe", "contains_production_data", "owner", "notes", "lifecycle_adapters",
    }
    for key in sorted(set(manifest) - allowed):
        errors.append(f"unsupported field: {key}")
    if manifest.get("schema_version") != "1.0.0":
        errors.append("schema_version must be 1.0.0")
    if not isinstance(manifest.get("fixture_id"), str) or not FIXTURE_ID.fullmatch(manifest["fixture_id"]):
        errors.append("fixture_id must be a lowercase stable identifier")
    for key in ("environment", "namespace", "owner"):
        if not isinstance(manifest.get(key), str) or not manifest[key].strip():
            errors.append(f"{key} must be a non-empty string")
    systems = manifest.get("systems")
    if not isinstance(systems, list) or any(not isinstance(item, str) or item not in SYSTEMS for item in systems):
        errors.append("systems must be an array of supported system names")
    elif len(set(systems)) != len(systems):
        errors.append("systems must not contain duplicates")
    for key in ("replay_safe", "concurrency_safe"):
        if not isinstance(manifest.get(key), bool):
            errors.append(f"{key} must be boolean")
    if manifest.get("contains_production_data") is not False:
        errors.append("contains_production_data must be false")
    setup, teardown = manifest.get("setup"), manifest.get("teardown")
    setup_hash, teardown_hash = manifest.get("setup_sha256"), manifest.get("teardown_sha256")
    stateful_systems = set(systems) - {"http"} if isinstance(systems, list) and all(isinstance(item, str) for item in systems) else set()
    adapters = manifest.get("lifecycle_adapters")
    if adapters is not None:
        if not isinstance(adapters, dict):
            errors.append("lifecycle_adapters must be an object keyed by system")
        else:
            if not adapters:
                errors.append("lifecycle_adapters must not be empty")
            if set(adapters) != stateful_systems:
                errors.append("lifecycle_adapters keys must exactly match stateful systems")
            if any(value is not None for value in (setup, teardown, setup_hash, teardown_hash)):
                errors.append("legacy setup/teardown fields must be omitted when lifecycle_adapters is used")
            for system, config in adapters.items():
                if system not in SYSTEMS - {"http"}:
                    errors.append(f"unsupported lifecycle adapter system: {system}")
                    continue
                if not isinstance(config, dict):
                    errors.append(f"lifecycle_adapters.{system} must be an object")
                    continue
                expected_fields = {"setup", "teardown", "setup_sha256", "teardown_sha256"}
                if set(config) != expected_fields:
                    errors.append(f"lifecycle_adapters.{system} must contain exactly {sorted(expected_fields)}")
                    continue
                suffix = ".sql" if system in {"gaussdb", "postgresql", "mysql"} else ".json"
                for phase in ("setup", "teardown"):
                    field = f"lifecycle_adapters.{system}.{phase}"
                    try:
                        path = safe_script_path(config.get(phase), repo_root, field)
                        if path.suffix.lower() != suffix:
                            errors.append(f"{field} must reference a {suffix} file")
                        expected_hash = config.get(phase + "_sha256")
                        if not isinstance(expected_hash, str) or not SHA256.fullmatch(expected_hash):
                            errors.append(f"{field}_sha256 must be a lowercase SHA-256 digest")
                        elif hashlib.sha256(path.read_bytes()).hexdigest() != expected_hash:
                            errors.append(f"{field}_sha256 does not match {config.get(phase)}")
                    except (OSError, ValueError) as exc:
                        errors.append(str(exc))
    else:
        if len(stateful_systems) > 1:
            errors.append("multi-system fixtures require lifecycle_adapters keyed by each stateful system")
        if stateful_systems and (setup is None or teardown is None):
            errors.append("stateful fixture systems require setup and teardown scripts")
        if setup is None and teardown is None:
            if setup_hash is not None or teardown_hash is not None:
                errors.append("script hashes must be omitted when setup/teardown scripts are absent")
        else:
            if setup is None or teardown is None:
                errors.append("setup and teardown must either both be present or both be null")
            for field, value, expected_hash in (
                ("setup", setup, setup_hash), ("teardown", teardown, teardown_hash)
            ):
                try:
                    path = safe_script_path(value, repo_root, field)
                    if not isinstance(expected_hash, str) or not SHA256.fullmatch(expected_hash):
                        errors.append(f"{field}_sha256 must be a lowercase SHA-256 digest")
                    elif hashlib.sha256(path.read_bytes()).hexdigest() != expected_hash:
                        errors.append(f"{field}_sha256 does not match {value}")
                except (OSError, ValueError) as exc:
                    errors.append(str(exc))
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--repo-root", default=".")
    args = parser.parse_args()
    try:
        manifest = load_manifest(args.manifest)
        errors = validate_manifest(manifest, Path(args.repo_root).resolve())
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        print(f"FIXTURE_OK fixture_id={manifest['fixture_id']} systems={len(manifest['systems'])}")
        return 0
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
