#!/usr/bin/env python3
"""生成历史用例人工审查包；仅展示脱敏元数据，不恢复原始请求值。"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any

DECISIONS = {"PENDING", "APPROVED", "REJECTED"}


def canonical_sha256(value: Any) -> str:
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def build_packet(drafts: dict[str, Any], seeds: dict[str, Any], ledger: dict[str, Any],
                 route_inventory: dict[str, Any], behavior_catalog: dict[str, Any],
                 source_review: dict[str, Any], oracle_report: dict[str, Any],
                 oracle_candidate: dict[str, Any]) -> dict[str, Any]:
    """验证 P22 台账摘要并按路由/Fixture 阻断生成审查条目。"""
    inputs = {
        "drafts": drafts, "seeds": seeds, "ledger": ledger,
        "route_inventory": route_inventory, "behavior_catalog": behavior_catalog,
        "source_review": source_review, "oracle_report": oracle_report,
        "oracle_candidate": oracle_candidate,
    }
    if not all(isinstance(value, dict) for value in inputs.values()):
        raise ValueError("historical review packet inputs must be JSON objects")
    for label, value in inputs.items():
        if value.get("schema_version") not in {"1.0.0", "1.1.0"}:
            raise ValueError(f"{label} schema_version is invalid")
    revision = route_inventory.get("source_revision")
    repository = route_inventory.get("source_repository")
    if (ledger.get("source_revision") != revision
            or ledger.get("source_repository") != repository
            or oracle_report.get("source_revision") != revision
            or source_review.get("source_revision") != revision):
        raise ValueError("historical review inputs do not share the same pinned source revision")
    expected_hashes = {
        "historical_drafts_sha256": canonical_sha256(drafts),
        "historical_seeds_sha256": canonical_sha256(seeds),
        "route_inventory_sha256": canonical_sha256(route_inventory),
        "behavior_catalog_sha256": canonical_sha256(behavior_catalog),
        "source_review_report_sha256": canonical_sha256(source_review),
        "oracle_approval_report_sha256": canonical_sha256(oracle_report),
        "oracle_candidate_catalog_sha256": canonical_sha256(oracle_candidate),
    }
    for field, digest in expected_hashes.items():
        if ledger.get(field) != digest:
            raise ValueError(f"historical ledger {field} does not match current input")

    scenarios = drafts.get("scenarios")
    seed_items = seeds.get("cases")
    ledger_items = ledger.get("reviews")
    if not all(isinstance(items, list) for items in (scenarios, seed_items, ledger_items)):
        raise ValueError("historical drafts, seeds and ledger reviews must be arrays")
    seed_by_id = {item.get("seed_id"): item for item in seed_items if isinstance(item, dict)}
    ledger_by_id = {item.get("behavior_id"): item for item in ledger_items if isinstance(item, dict)}
    if len(seed_by_id) != len(seed_items) or len(ledger_by_id) != len(ledger_items):
        raise ValueError("historical seed or ledger entries contain invalid or duplicate IDs")
    if len(scenarios) != len(seed_items) or len(scenarios) != len(ledger_items):
        raise ValueError("historical drafts, seeds and ledger must have identical entry counts")

    rows = []
    for index, draft in enumerate(scenarios):
        if not isinstance(draft, dict):
            raise ValueError(f"historical scenarios[{index}] must be an object")
        behavior_id = draft.get("behavior_id")
        seed = seed_by_id.get(behavior_id)
        review = ledger_by_id.get(behavior_id)
        if seed is None or review is None:
            raise ValueError(f"{behavior_id}: seed or ledger review is missing")
        request = draft.get("request_template")
        if not isinstance(request, dict):
            raise ValueError(f"{behavior_id}: request_template is missing")
        if (draft.get("historical_case_id") != seed.get("historical_case_id")
                or request.get("method") != seed.get("method")
                or request.get("path") != seed.get("path")):
            raise ValueError(f"{behavior_id}: historical seed and draft metadata differ")
        decision = review.get("decision")
        if decision not in DECISIONS:
            raise ValueError(f"{behavior_id}: historical review decision is invalid")
        rows.append({
            "behavior_id": behavior_id,
            "historical_case_id": draft.get("historical_case_id"),
            "group": draft.get("group"),
            "title": draft.get("title"),
            "method": request.get("method"),
            "path": request.get("path"),
            "route_review": draft.get("route_review"),
            "source_match_status": review.get("source_match_status"),
            "source_review_status": review.get("source_review_status"),
            "parent_oracle_approved": review.get("parent_oracle_approved") is True,
            "blocking_reasons": review.get("blocking_reasons", []),
            "decision": decision,
            "query_parameter_names": sorted(request.get("query", {}).keys())
            if isinstance(request.get("query"), dict) else [],
            "path_parameter_names": sorted(request.get("path_params", {}).keys())
            if isinstance(request.get("path_params"), dict) else [],
            "body_present_in_history": request.get("body_present_in_history") is True,
            "unresolved_fixture_fields": draft.get("unresolved_fixture_fields", []),
            "review_notes": draft.get("review_notes", []),
            "scenario_enabled": False,
        })
    rows.sort(key=lambda item: item["behavior_id"])
    route_counts = {
        category: sum(item["route_review"] == category for item in rows)
        for category in ("FIXTURE_REQUIRED", "ROUTE_UNMAPPED", "METHOD_MISMATCH")
    }
    summary = {
        "draft_total": len(rows),
        "pending_total": sum(item["decision"] == "PENDING" for item in rows),
        "approved_total": sum(item["decision"] == "APPROVED" for item in rows),
        "rejected_total": sum(item["decision"] == "REJECTED" for item in rows),
        "by_route_review": route_counts,
        "parent_oracle_approved": sum(item["parent_oracle_approved"] for item in rows),
        "scenario_enabled": 0,
        "original_request_values_recovered": 0,
    }
    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.historical-review-packet",
        "status": "PENDING_REVIEW" if summary["pending_total"] else "ALL_REVIEWED",
        "source_repository": repository,
        "source_revision": revision,
        "input_sha256": expected_hashes,
        "summary": summary,
        "policy": [
            "Historical request values and response bodies were not recovered; only sanitized metadata is displayed.",
            "FIXTURE_REQUIRED cases need synthetic typed values and isolated fixture manifests.",
            "ROUTE_UNMAPPED and METHOD_MISMATCH cases cannot be promoted until the route mapping is independently resolved.",
            "A historical case cannot be promoted while its parent Golden Route Oracle is unapproved.",
            "This packet never enables scenarios or invents expected behavior."
        ],
        "reviews": rows,
    }


def render_markdown(packet: dict[str, Any]) -> str:
    summary = packet["summary"]
    lines = [
        "# Historical Case Review Packet",
        "",
        f"- Status: {packet['status']}",
        f"- Pinned backend revision: {packet['source_revision']}",
        f"- Historical drafts: {summary['draft_total']}",
        f"- Pending: {summary['pending_total']}",
        f"- Approved: {summary['approved_total']}",
        f"- Rejected: {summary['rejected_total']}",
        f"- Parent Oracle approvals: {summary['parent_oracle_approved']}",
        f"- Scenarios enabled: {summary['scenario_enabled']}",
        f"- Original request values recovered: {summary['original_request_values_recovered']}",
        "",
        "| Route review | Count |",
        "| --- | ---: |",
    ]
    for category, count in summary["by_route_review"].items():
        lines.append(f"| {category} | {count} |")
    lines.extend([
        "",
        "> The original request values and response bodies were discarded. This packet contains metadata only; it does not define expected responses.",
        "",
    ])
    for item in packet["reviews"]:
        lines.extend([
            f"## {item['behavior_id']} — {item['method']} {item['path']}",
            "",
            f"- Historical case: {item['historical_case_id']}",
            f"- Route review: {item['route_review']}",
            f"- Java source: {item['source_match_status']}",
            f"- Source review: {item['source_review_status']}",
            f"- Parent Golden Route Oracle approved: {item['parent_oracle_approved']}",
            f"- Human decision: {item['decision']}",
            f"- Query parameter names: {', '.join(item['query_parameter_names']) or 'none'}",
            f"- Path parameter names: {', '.join(item['path_parameter_names']) or 'none'}",
            f"- Historical body present: {item['body_present_in_history']}",
            f"- Unresolved fixture fields: {', '.join(item['unresolved_fixture_fields']) or 'none'}",
            f"- Blocking reasons: {', '.join(item['blocking_reasons']) or 'none'}",
            "",
            "Review notes:",
            "",
        ])
        for note in item["review_notes"]:
            lines.append(f"- {note}")
        lines.extend(["", "---", ""])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drafts", required=True)
    parser.add_argument("--seeds", required=True)
    parser.add_argument("--ledger", required=True)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--behavior-catalog", required=True)
    parser.add_argument("--source-review-report", required=True)
    parser.add_argument("--oracle-approval-report", required=True)
    parser.add_argument("--oracle-candidate-catalog", required=True)
    parser.add_argument("--markdown-output", required=True)
    args = parser.parse_args()
    try:
        packet = build_packet(
            json.loads(Path(args.drafts).read_text(encoding="utf-8")),
            json.loads(Path(args.seeds).read_text(encoding="utf-8")),
            json.loads(Path(args.ledger).read_text(encoding="utf-8")),
            json.loads(Path(args.route_inventory).read_text(encoding="utf-8")),
            json.loads(Path(args.behavior_catalog).read_text(encoding="utf-8")),
            json.loads(Path(args.source_review_report).read_text(encoding="utf-8")),
            json.loads(Path(args.oracle_approval_report).read_text(encoding="utf-8")),
            json.loads(Path(args.oracle_candidate_catalog).read_text(encoding="utf-8")),
        )
        output = Path(args.markdown_output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(render_markdown(packet), encoding="utf-8")
        print("HISTORICAL_REVIEW_PACKET_OK " + " ".join(
            f"{key}={value}" for key, value in packet["summary"].items()
            if not isinstance(value, dict)
        ))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
