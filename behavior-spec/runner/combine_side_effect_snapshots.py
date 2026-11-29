#!/usr/bin/env python3
"""将同一隔离 Fixture 的 before/after 快照合并为比较器可消费的副作用证据。"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

COUNTERS = {
    "count", "row_count", "key_count", "document_count", "message_count",
    "bytes", "offset", "partition_count", "success_count", "failure_count",
    "stream_length", "index_count",
}


def load(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read phase snapshot: {exc}") from exc


def combine(before: Any, after: Any) -> dict[str, Any]:
    """只计算计数差，并把前后状态摘要放入 delta 以验证跨实现状态一致。"""
    if not isinstance(before, dict) or not isinstance(after, dict):
        raise ValueError("before and after snapshots must be objects")
    for field in ("schema_version", "behavior_id", "fixture_id", "environment_id"):
        if before.get(field) != after.get(field):
            raise ValueError(f"before/after {field} mismatch")
    if before.get("schema_version") != "1.0.0" or before.get("phase") != "before" or after.get("phase") != "after":
        raise ValueError("snapshots must be schema 1.0.0 with before/after phases")
    def index(snapshot: dict[str, Any]) -> dict[tuple[str, str], dict[str, Any]]:
        items = snapshot.get("side_effects")
        if not isinstance(items, list):
            raise ValueError("side_effects must be an array")
        result = {}
        for item in items:
            if not isinstance(item, dict) or not isinstance(item.get("system"), str) or not isinstance(item.get("scope"), str):
                raise ValueError("malformed side-effect scope")
            key = (item["system"], item["scope"])
            if key in result:
                raise ValueError("duplicate side-effect scope")
            metrics = item.get("metrics")
            if not isinstance(metrics, dict):
                raise ValueError("scope metrics must be an object")
            result[key] = metrics
        return result
    left, right = index(before), index(after)
    if set(left) != set(right):
        raise ValueError("before/after system and scope sets differ")
    output = []
    for system, scope in sorted(left):
        b, a = left[(system, scope)], right[(system, scope)]
        if set(b) != set(a):
            raise ValueError(f"before/after metric fields differ for {system}/{scope}")
        delta = {}
        for key in sorted(COUNTERS & set(b)):
            if not isinstance(b[key], int) or isinstance(b[key], bool) or not isinstance(a[key], int) or isinstance(a[key], bool):
                raise ValueError(f"counter metric {key} must be an integer")
            delta[key] = a[key] - b[key]
        if "digest" in b:
            delta["before_digest"] = b["digest"]
            delta["after_digest"] = a["digest"]
        output.append({"behavior_id": before["behavior_id"], "system": system, "scope": scope,
                       "before": b, "after": a, "delta": delta})
    return {"schema_version": "1.0.0", "side_effects": output}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", required=True)
    parser.add_argument("--after", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    try:
        result = combine(load(args.before), load(args.after))
        output = Path(args.out)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"SIDE_EFFECT_SNAPSHOTS_COMBINED items={len(result['side_effects'])}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
