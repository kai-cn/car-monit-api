#!/usr/bin/env python3
"""生成 Oracle 人工审查包；只整理源码证据，不生成预期行为或审批。"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


def _route_key(item: dict[str, Any]) -> tuple[str, str]:
    return item.get("method", ""), item.get("path", "")


def _source_link(repository: str, revision: str, source: dict[str, Any]) -> str:
    path = source.get("source_file")
    line = source.get("source_line")
    if not isinstance(path, str) or not isinstance(line, int) or isinstance(line, bool):
        return "source location unavailable"
    return f"https://github.com/{repository}/blob/{revision}/{path}#L{line}"


def build_packet(queue: dict[str, Any], trace: dict[str, Any],
                 source_review: dict[str, Any]) -> dict[str, Any]:
    """校验三份证据的版本关联并生成只读 Oracle 审查条目。"""
    if not all(isinstance(value, dict) for value in (queue, trace, source_review)):
        raise ValueError("Oracle review packet inputs must be JSON objects")
    for value, label in ((queue, "Oracle review queue"), (trace, "Java service trace"),
                         (source_review, "Java source review report")):
        if value.get("schema_version") != "1.0.0":
            raise ValueError(f"{label} schema_version must be 1.0.0")
    repository = queue.get("source_repository")
    revision = queue.get("source_revision")
    if not isinstance(repository, str) or not isinstance(revision, str):
        raise ValueError("Oracle review queue source identity is missing")
    for value, label in ((trace, "Java service trace"), (source_review, "Java source review report")):
        if value.get("source_repository") != repository or value.get("source_revision") != revision:
            raise ValueError(f"{label} does not match the pinned Oracle review source revision")

    queue_items = queue.get("oracle_review_queue")
    trace_routes = trace.get("routes")
    source_reviews = source_review.get("reviews")
    if not all(isinstance(items, list) for items in (queue_items, trace_routes, source_reviews)):
        raise ValueError("Oracle queue, Java trace and source reviews must contain arrays")
    trace_by_route = {_route_key(item): item for item in trace_routes if isinstance(item, dict)}
    review_by_route = {_route_key(item): item for item in source_reviews if isinstance(item, dict)}
    if len(trace_by_route) != len(trace_routes):
        raise ValueError("Java service trace contains invalid or duplicate route keys")
    if len(review_by_route) != len(source_reviews):
        raise ValueError("Java source review report contains invalid or duplicate route keys")
    queue_keys = [_route_key(item) for item in queue_items if isinstance(item, dict)]
    review_ids = [item.get("review_id") for item in queue_items if isinstance(item, dict)]
    if len(queue_keys) != len(queue_items) or len(set(queue_keys)) != len(queue_keys):
        raise ValueError("Oracle review queue contains invalid or duplicate routes")
    if len(review_ids) != len(queue_items) or len(set(review_ids)) != len(review_ids):
        raise ValueError("Oracle review queue contains invalid or duplicate review IDs")

    rows = []
    for index, item in enumerate(queue_items):
        if not isinstance(item, dict):
            raise ValueError(f"oracle_review_queue[{index}] must be an object")
        key = _route_key(item)
        trace_item = trace_by_route.get(key)
        if trace_item is None:
            raise ValueError(f"Java service trace is missing {key[0]} {key[1]}")
        source_review_item = review_by_route.get(key)
        java_sources = trace_item.get("java_sources", [])
        if not isinstance(java_sources, list):
            raise ValueError(f"Java source list is invalid for {key[0]} {key[1]}")
        source_entries = []
        direct_calls = []
        service_calls = []
        for source in java_sources:
            if not isinstance(source, dict):
                raise ValueError(f"Java source entry is invalid for {key[0]} {key[1]}")
            source_entries.append({
                "controller": source.get("controller"),
                "method_name": source.get("method_name"),
                "source_file": source.get("source_file"),
                "source_line": source.get("source_line"),
                "source_permalink": _source_link(repository, revision, source),
            })
            direct_calls.extend(
                call for call in source.get("controller_direct_dependency_calls", [])
                if isinstance(call, dict)
            )
            service_calls.extend(
                call for call in source.get("service_call_traces", [])
                if isinstance(call, dict)
            )
        implementations_found = sum(
            len(call.get("implementations", []))
            for call in service_calls if isinstance(call.get("implementations"), list)
        )
        source_status = (
            source_review_item.get("review_status") if source_review_item else
            "EXACT_SOURCE_MATCH" if trace_item.get("source_match_status") == "EXACT_SOURCE_MATCH"
            else "PENDING"
        )
        oracle_template = item.get("oracle_template")
        if not isinstance(oracle_template, dict):
            raise ValueError(f"{item.get('review_id')}: oracle_template is missing")
        if oracle_template.get("approved") is not False:
            raise ValueError(f"{item.get('review_id')}: review packet input must not contain an approved Oracle")
        if item.get("review_status") != "PENDING":
            raise ValueError(f"{item.get('review_id')}: Oracle review packet accepts PENDING items only")
        scenario_template = item.get("scenario_template")
        if not isinstance(scenario_template, dict) or scenario_template.get("enabled") is not False:
            raise ValueError(f"{item.get('review_id')}: scenario template must remain disabled")
        rows.append({
            "review_id": item.get("review_id"),
            "method": key[0],
            "path": key[1],
            "oracle_review_status": item.get("review_status"),
            "source_match_status": trace_item.get("source_match_status"),
            "source_review_status": source_status,
            "approval_blockers": item.get("approval_blockers", []),
            "java_sources": source_entries,
            "controller_direct_dependency_calls": direct_calls,
            "service_call_traces": service_calls,
            "service_implementations_found": implementations_found,
            "required_review": item.get("required_review", []),
            "oracle_approved": False,
            "scenario_enabled": False,
        })
    rows.sort(key=lambda item: item.get("review_id") or "")
    summary = {
        "routes_total": len(rows),
        "oracle_pending": sum(item["oracle_review_status"] == "PENDING" for item in rows),
        "routes_with_exact_java_source": sum(item["source_match_status"] == "EXACT_SOURCE_MATCH" for item in rows),
        "routes_without_exact_java_source": sum(item["source_match_status"] != "EXACT_SOURCE_MATCH" for item in rows),
        "source_reviews_pending": sum(item["source_review_status"] == "PENDING" for item in rows),
        "routes_with_service_calls": sum(bool(item["service_call_traces"]) for item in rows),
        "service_implementation_references": sum(item["service_implementations_found"] for item in rows),
        "oracle_approved": 0,
        "scenarios_enabled": 0,
    }
    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.oracle-review-packet",
        "status": "PENDING_REVIEW",
        "source_repository": repository,
        "source_revision": revision,
        "summary": summary,
        "policy": [
            "This packet is a source-review aid, not an Oracle or behavior specification.",
            "Do not infer response status, body, pagination, errors or side effects from route names.",
            "All Oracle entries remain unapproved and all scenarios remain disabled.",
            "Use product specifications, verified runtime observations and isolated fixtures to approve expected behavior."
        ],
        "reviews": rows,
    }


def render_markdown(packet: dict[str, Any]) -> str:
    summary = packet["summary"]
    lines = [
        "# Oracle Review Packet",
        "",
        f"- Status: {packet['status']}",
        f"- Pinned Java revision: {packet['source_revision']}",
        f"- Golden Routes: {summary['routes_total']}",
        f"- Exact Java source routes: {summary['routes_with_exact_java_source']}",
        f"- Java source mapping gaps: {summary['routes_without_exact_java_source']}",
        f"- Source reviews pending: {summary['source_reviews_pending']}",
        f"- Oracle reviews pending: {summary['oracle_pending']}",
        f"- Oracle approvals: {summary['oracle_approved']}",
        "",
        "> No expected response or side-effect behavior is inferred by this packet. All Oracle entries are PENDING and all scenarios are disabled.",
        "",
    ]
    for item in packet["reviews"]:
        lines.extend([
            f"## {item['review_id']} — {item['method']} {item['path']}",
            "",
            f"- Java route match: {item['source_match_status']}",
            f"- Source review: {item['source_review_status']}",
            f"- Oracle review: {item['oracle_review_status']}",
            f"- Approval blockers: {', '.join(item['approval_blockers']) or 'none reported'}",
            "- Java source:",
        ])
        if item["java_sources"]:
            for source in item["java_sources"]:
                lines.append(
                    f"  - [{source['controller']}.{source['method_name']}]"
                    f"({source['source_permalink']})"
                )
        else:
            lines.append("  - No exact Java source was found by the static route inventory.")
        if item["controller_direct_dependency_calls"]:
            lines.append("- Direct dependencies:")
            for call in item["controller_direct_dependency_calls"]:
                lines.append(
                    f"  - {call.get('field_type')}.{call.get('method_name')}"
                    f" ({call.get('dependency_kind')})"
                )
        if item["service_call_traces"]:
            lines.append("- Service traces:")
            for call in item["service_call_traces"]:
                implementations = call.get("implementations", [])
                lines.append(
                    f"  - {call.get('service_type')}.{call.get('service_method')}"
                    f": {call.get('status')}; implementations={len(implementations)}"
                )
        lines.extend(["", "Required review:", ""])
        for requirement in item["required_review"]:
            lines.append(f"- {requirement}")
        lines.extend(["", "---", ""])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--oracle-queue", required=True)
    parser.add_argument("--service-trace", required=True)
    parser.add_argument("--source-review-report", required=True)
    parser.add_argument("--markdown-output", required=True)
    args = parser.parse_args()
    try:
        queue = json.loads(Path(args.oracle_queue).read_text(encoding="utf-8"))
        trace = json.loads(Path(args.service_trace).read_text(encoding="utf-8"))
        source_review = json.loads(Path(args.source_review_report).read_text(encoding="utf-8"))
        packet = build_packet(queue, trace, source_review)
        output = Path(args.markdown_output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(render_markdown(packet), encoding="utf-8")
        summary = packet["summary"]
        print("ORACLE_REVIEW_PACKET_OK " + " ".join(
            f"{key}={value}" for key, value in summary.items()
        ))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
