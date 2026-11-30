#!/usr/bin/env python3
"""Merge privacy-safe DB/cache/search/message snapshots into HTTP probe artifacts.

This tool does not connect to datastores. It accepts aggregate snapshots produced by
reviewed, isolated-environment adapters and refuses raw keys/documents/messages.
"""
from __future__ import annotations
import argparse
import json
import sys
from pathlib import Path
from typing import Any

SYSTEMS = {"mysql", "postgresql", "gaussdb", "redis", "elasticsearch", "kafka"}
METRIC_KEYS = {
    "count", "row_count", "key_count", "document_count", "message_count",
    "bytes", "digest", "sha256", "keys_digest", "documents_digest",
    "messages_digest", "watermark", "offset", "partition_count",
    "success_count", "failure_count", "exists", "stream_length",
    "index_count", "min_timestamp", "max_timestamp", "before_digest", "after_digest",
}


def load(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read JSON file {path}: {exc}") from exc


def validate_metrics(value: Any, where: str, allow_negative: bool = False) -> None:
    if not isinstance(value, dict):
        raise ValueError(f"{where} must be an object of aggregate metrics")
    for key, item in value.items():
        if key not in METRIC_KEYS:
            raise ValueError(f"{where} contains forbidden or unknown field: {key}")
        if isinstance(item, (dict, list)):
            raise ValueError(f"{where}.{key} must be a scalar; raw records are forbidden")
        integer_keys = {"count", "row_count", "key_count", "document_count", "message_count",
                        "bytes", "offset", "partition_count", "success_count", "failure_count",
                        "stream_length", "index_count"}
        digest_keys = {"digest", "sha256", "keys_digest", "documents_digest", "messages_digest", "before_digest", "after_digest"}
        if key in integer_keys and (not isinstance(item, int) or isinstance(item, bool) or (item < 0 and not allow_negative)):
            raise ValueError(f"{where}.{key} must be a non-negative integer")
        if key == "exists" and not isinstance(item, bool):
            raise ValueError(f"{where}.{key} must be boolean")
        if key in digest_keys and (not isinstance(item, str) or len(item) != 64 or any(ch not in "0123456789abcdef" for ch in item)):
            raise ValueError(f"{where}.{key} must be a lowercase SHA-256 digest")
        if key in {"watermark", "min_timestamp", "max_timestamp"} and not isinstance(item, (str, int)):
            raise ValueError(f"{where}.{key} must be a string or integer")


def validate_snapshot(snapshot: Any) -> list[dict[str, Any]]:
    if not isinstance(snapshot, dict) or snapshot.get("schema_version") != "1.0.0":
        raise ValueError("side-effect snapshot must use schema_version 1.0.0")
    items = snapshot.get("side_effects")
    if not isinstance(items, list):
        raise ValueError("side_effects must be an array")
    seen = set()
    for i, item in enumerate(items):
        if not isinstance(item, dict):
            raise ValueError(f"side_effects[{i}] must be an object")
        bid, system, scope = item.get("behavior_id"), item.get("system"), item.get("scope")
        if not isinstance(bid, str) or not bid:
            raise ValueError(f"side_effects[{i}].behavior_id is required")
        if not isinstance(system, str) or system not in SYSTEMS:
            raise ValueError(f"side_effects[{i}].system is invalid")
        if not isinstance(scope, str) or not scope:
            raise ValueError(f"side_effects[{i}].scope is required")
        identity = (bid, system, scope)
        if identity in seen:
            raise ValueError(f"duplicate side-effect evidence: {bid}/{system}/{scope}")
        seen.add(identity)
        for phase in ("before", "after", "delta"):
            validate_metrics(item.get(phase), f"side_effects[{i}].{phase}", allow_negative=(phase == "delta"))
    return items


def merge(artifact: Any, snapshot: Any) -> dict[str, Any]:
    if (not isinstance(artifact, dict) or artifact.get("schema_version") != "1.0.0"
            or not isinstance(artifact.get("variant"), str) or not artifact["variant"]
            or not isinstance(artifact.get("endpoints"), list)):
        raise ValueError("probe artifact must be a versioned envelope with variant and endpoints array")
    items = validate_snapshot(snapshot)
    result = json.loads(json.dumps(artifact, ensure_ascii=False))
    rows: dict[str, dict[str, Any]] = {}
    for row in result["endpoints"]:
        if not isinstance(row, dict) or not isinstance(row.get("behavior_id"), str):
            continue
        bid = row["behavior_id"]
        if bid in rows:
            raise ValueError(f"duplicate behavior_id in probe artifact: {bid}")
        rows[bid] = row
    for item in items:
        row = rows.get(item["behavior_id"])
        if row is None:
            raise ValueError(f"side-effect evidence references unknown behavior_id: {item['behavior_id']}")
        evidence = {key: item[key] for key in ("system", "scope", "before", "after", "delta")}
        existing = row.setdefault("side_effects", [])
        if not isinstance(existing, list):
            raise ValueError(f"{item['behavior_id']}.side_effects must be an array")
        if any(x.get("system") == evidence["system"] and x.get("scope") == evidence["scope"]
               for x in existing if isinstance(x, dict)):
            raise ValueError(f"duplicate existing side-effect evidence for {item['behavior_id']}")
        existing.append(evidence)
    return result


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--artifact", required=True)
    ap.add_argument("--snapshot", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    try:
        result = merge(load(args.artifact), load(args.snapshot))
        output = Path(args.out)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"SIDE_EFFECTS_MERGED items={sum(len(row.get('side_effects', [])) for row in result['endpoints'])}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
