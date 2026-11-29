#!/usr/bin/env python3
"""把静态源码追溯结果整理为人工 Oracle 审批队列，不生成任何预期业务值。"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


def build_review_queue(route_inventory: dict[str, Any],
                       service_trace: dict[str, Any]) -> dict[str, Any]:
    source_routes = route_inventory.get("routes")
    traced_routes = service_trace.get("routes")
    if not isinstance(source_routes, list) or not isinstance(traced_routes, list):
        raise ValueError("route inventory and service trace must contain routes arrays")
    traced_by_key = {
        (item.get("method"), item.get("path")): item
        for item in traced_routes if isinstance(item, dict)
    }
    queue = []
    for index, route in enumerate(source_routes, start=1):
        key = (route.get("method"), route.get("path"))
        trace = traced_by_key.get(key)
        if trace is None:
            raise ValueError(f"service trace is missing route {key[0]} {key[1]}")
        sources = []
        for source in route.get("java_sources", []):
            trace_source = next((
                item for item in trace.get("java_sources", [])
                if item.get("source_file") == source.get("source_file")
                and item.get("method_name") == source.get("method_name")
            ), {})
            dependency_hints = []
            for call in trace_source.get("controller_direct_dependency_calls", []):
                dependency_hints.append({
                    "dependency_kind": call.get("dependency_kind", "UNKNOWN"),
                    "field_name": call.get("field_name"),
                    "method_name": call.get("method_name")
                })
            for service in trace_source.get("service_call_traces", []):
                for implementation in service.get("implementations", []):
                    for call in implementation.get("direct_dependency_calls", []):
                        dependency_hints.append({
                            "dependency_kind": call.get("dependency_kind", "UNKNOWN"),
                            "field_name": call.get("field_name"),
                            "method_name": call.get("method_name"),
                            "mapper_evidence": call.get("mapper_evidence", {}).get("status")
                        })
            sources.append({
                "controller": source.get("controller"),
                "method_name": source.get("method_name"),
                "source_file": source.get("source_file"),
                "source_line": source.get("source_line"),
                "preauthorize_annotation_present": source.get("preauthorize_annotation_present"),
                "transactional_annotation_present": source.get("transactional_annotation_present"),
                "service_call_traces": trace_source.get("service_call_traces", []),
                "dependency_hints": dependency_hints
            })
        blockers = []
        if route.get("source_match_status") != "EXACT_SOURCE_MATCH":
            blockers.append("JAVA_ROUTE_SOURCE_MAPPING_REQUIRES_REVIEW")
        if not sources:
            blockers.append("JAVA_CONTROLLER_IMPLEMENTATION_NOT_FOUND")
        if any(
            service.get("status") != "SERVICE_IMPLEMENTATION_FOUND"
            for source in sources for service in source.get("service_call_traces", [])
        ):
            blockers.append("SERVICE_IMPLEMENTATION_TRACE_INCOMPLETE")
        queue.append({
            "review_id": f"ORACLE-REVIEW-{index:03d}",
            "method": route.get("method"),
            "path": route.get("path"),
            "source_match_status": route.get("source_match_status"),
            "review_status": "PENDING",
            "approval_blockers": blockers,
            "java_source_evidence": sources,
            "oracle_template": {
                "approved": False,
                "source": None,
                "evidence": [],
                "fixture_id": None,
                "reviewer": None,
                "decision_id": None,
                "approved_at": None
            },
            "scenario_template": {
                "enabled": False,
                "synthetic_path_params": {},
                "synthetic_query": {},
                "synthetic_body": None,
                "assertions": None,
                "comparison": None,
                "side_effect_assertions": []
            },
            "required_review": [
                "确认 Java 路由来源与网关/Servlet 实际路径一致",
                "审查 Controller -> Service -> Mapper/外部依赖调用及异常分支",
                "使用合成数据建立可重放 Fixture，并提供 setup/teardown 与副作用 scope",
                "通过隔离环境采集至少一个实现的真实响应和副作用证据",
                "由维护者签署 Oracle decision 后才允许晋级为 enabled 场景"
            ]
        })
    source_summary = route_inventory.get("summary", {})
    service_summary = service_trace.get("summary", {})
    return {
        "schema_version": "1.0.0",
        "queue_id": "car-monit-api.behavior-oracle-review-queue",
        "source_repository": route_inventory.get("source_repository"),
        "source_revision": route_inventory.get("source_revision"),
        "summary": {
            "routes_total": len(queue),
            "pending_total": len(queue),
            "approved_total": 0,
            "routes_with_exact_java_source": source_summary.get("exact_source_matches", 0),
            "routes_without_exact_java_source": (
                source_summary.get("template_shape_matches", 0)
                + source_summary.get("ambiguous_matches", 0)
                + source_summary.get("java_source_not_found", 0)
            ),
            "service_implementations_found": service_summary.get("service_implementations_found", 0),
            "mapper_xml_statement_matches": service_summary.get("mapper_xml_statement_matches", 0)
        },
        "oracle_review_queue": queue,
        "policy": [
            "该队列仅汇总源码导航证据，不包含任何推测的 HTTP 状态码、响应体、排序、分页、异常或副作用期望值。",
            "源码注解和静态调用不能替代真实服务运行证据。",
            "所有条目初始为 PENDING 且 enabled=false；禁止自动批准或自动晋级。"
        ]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--service-trace", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        route_inventory = json.loads(Path(args.route_inventory).read_text(encoding="utf-8"))
        service_trace = json.loads(Path(args.service_trace).read_text(encoding="utf-8"))
        queue = build_review_queue(route_inventory, service_trace)
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print("ORACLE_REVIEW_QUEUE_OK " + " ".join(
            f"{key}={value}" for key, value in queue["summary"].items()
        ))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
