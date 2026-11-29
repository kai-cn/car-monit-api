#!/usr/bin/env python3
"""Run an approved SQL fixture lifecycle phase against a dedicated isolated database.

This command is intentionally separate from the behavior matrix. It never runs as
part of an HTTP probe and requires three independent confirmations: a protected
environment secret, an exact fixture-id CLI confirmation, and an environment-id
match. Only PostgreSQL/GaussDB and MySQL are supported; other systems fail closed.
"""
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
VALIDATOR_PATH = Path(__file__).with_name("validate_fixture.py")
SPEC = importlib.util.spec_from_file_location("validate_fixture", VALIDATOR_PATH)
validator = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(validator)

SYSTEM_ENV = {
    "gaussdb": ("BEHAVIOR_SPEC_FIXTURE_GAUSSDB_DSN", "psycopg"),
    "postgresql": ("BEHAVIOR_SPEC_FIXTURE_POSTGRESQL_DSN", "psycopg"),
    "mysql": ("BEHAVIOR_SPEC_FIXTURE_MYSQL_DSN", "pymysql"),
}
def load_sql_statements(script: Path) -> list[str]:
    """Split ordinary SQL statements; reject client directives and empty scripts."""
    content = script.read_text(encoding="utf-8")
    if not content.strip():
        raise ValueError("fixture lifecycle SQL script is empty")
    if re.search(r"(?im)^\\(?:connect|include|i|copy)\\b|^\\s*DELIMITER\\s+", content):
        raise ValueError("psql/mysql client directives are not supported")
    try:
        import sqlparse
    except ImportError:
        raise ValueError("sqlparse dependency is required for fixture lifecycle") from None
    statements = [item.strip() for item in sqlparse.split(content) if item.strip()]
    if not statements:
        raise ValueError("fixture lifecycle SQL script has no executable statements")
    return statements


def connect(system: str, dsn: str):
    if system in ("gaussdb", "postgresql"):
        import psycopg
        return psycopg.connect(dsn, connect_timeout=10)
    if system == "mysql":
        import pymysql
        from urllib.parse import urlsplit, unquote
        parsed = urlsplit(dsn)
        if parsed.scheme not in ("mysql", "mysql+pymysql") or not parsed.hostname or not parsed.path:
            raise ValueError("MySQL DSN must use mysql://user:password@host:port/database")
        return pymysql.connect(
            host=parsed.hostname, port=parsed.port or 3306,
            user=unquote(parsed.username or ""), password=unquote(parsed.password or ""),
            database=parsed.path.lstrip("/"), connect_timeout=10,
            charset="utf8mb4", autocommit=False,
        )
    raise ValueError("unsupported fixture lifecycle database system")


def run_phase(manifest: dict[str, Any], phase: str, repo_root: Path,
              confirm_fixture_id: str, expected_environment: str) -> int:
    errors = validator.validate_manifest(manifest, repo_root)
    if errors:
        raise ValueError("invalid fixture manifest: " + "; ".join(errors))
    if manifest["fixture_id"] != confirm_fixture_id:
        raise ValueError("--confirm-fixture-id does not exactly match manifest fixture_id")
    if manifest["environment"] != expected_environment:
        raise ValueError("manifest environment does not match --expected-environment")
    if os.environ.get("BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID") != expected_environment:
        raise ValueError("protected environment id does not match --expected-environment")
    if os.environ.get("BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE") != manifest["fixture_id"]:
        raise ValueError("protected lifecycle approval secret must equal the exact fixture_id")
    systems = [item for item in manifest["systems"] if item != "http"]
    if len(systems) != 1 or systems[0] not in SYSTEM_ENV:
        raise ValueError("lifecycle execution supports exactly one database system: gaussdb, postgresql, or mysql")
    system = systems[0]
    env_name, _driver = SYSTEM_ENV[system]
    dsn = os.environ.get(env_name)
    if not dsn:
        raise ValueError(f"missing dedicated database connection secret: {env_name}")
    script_field = "setup" if phase == "setup" else "teardown"
    script = validator.safe_script_path(manifest.get(script_field), repo_root, script_field)
    if script.suffix.lower() != ".sql":
        raise ValueError(f"{script_field} must reference a .sql file")
    expected_hash = manifest.get(script_field + "_sha256")
    import hashlib
    actual_hash = hashlib.sha256(script.read_bytes()).hexdigest()
    if actual_hash != expected_hash:
        raise ValueError(f"{script_field} script SHA-256 changed after manifest validation")
    statements = load_sql_statements(script)
    connection = connect(system, dsn)
    try:
        with connection.cursor() as cursor:
            for statement in statements:
                cursor.execute(statement)
        connection.commit()
    except Exception as exc:
        try:
            connection.rollback()
        finally:
            connection.close()
        raise RuntimeError(f"database lifecycle failed ({type(exc).__name__}); details suppressed to protect credentials") from None
    else:
        connection.close()
    print(f"FIXTURE_LIFECYCLE_OK fixture_id={manifest['fixture_id']} phase={phase} system={system} statements={len(statements)}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--phase", choices=("setup", "teardown"), required=True)
    parser.add_argument("--confirm-fixture-id", required=True)
    parser.add_argument("--expected-environment", required=True)
    parser.add_argument("--repo-root", default=str(ROOT))
    args = parser.parse_args()
    try:
        manifest = validator.load_manifest(args.manifest)
        return run_phase(manifest, args.phase, Path(args.repo_root).resolve(),
                         args.confirm_fixture_id, args.expected_environment)
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}; details suppressed to protect credentials", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
