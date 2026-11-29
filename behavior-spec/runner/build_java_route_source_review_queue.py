#!/usr/bin/env python3
"""为未精确匹配的 Java 路由生成只读人工裁决队列和待填写台账模板。"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

REVISION_RE = re.compile(r"^[0-9a-f]{40}$")
ALLOWED_UNMATCHED = {
    "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER",
    "AMBIGUOUS_SOURCE_MATCH",
    "AMBIGUOUS_TEMPLATE_MATCH",
    "JAVA_SOURCE_NOT_FOUND",
}


def canonical_sha256(value: Any) -> str:
    """对 JSON 数据按稳定键顺序计算摘要。"""
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def source_identity(source: dict[str, Any]) -> dict[str, Any]:
    """提取 Java 路由来源的稳定身份字段。"""
    fields = (
        "method", "path", "source_file", "package", "controller",
        "method_name", "source_line", "mapping_annotation",
    )
    return {key: source.get(key) for key in fields}


def source_id(source: dict[str, Any]) -> str:
    """生成与源码行和映射声明绑定的稳定来源 ID。"""
    return canonical_sha256(source_identity(source))


def build_review_queue(route_inventory: dict[str, Any],
                       behavior_catalog: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    """为非精确映射路由建立待审查清单，不推断或批准任何映射。"""
    if route_inventory.get("schema_version") != "1.0.0":
        raise ValueError("route inventory schema_version must be 1.0.0")
    source_revision = route_inventory.get("source_revision")
    if not isinstance(source_revision, str) or not REVISION_RE.fullmatch(source_revision):
        raise ValueError("route inventory source_revision must be a full commit SHA")
    if route_inventory.get("source_repository") != "kai-cn/car-monit-backend":
        raise ValueError("unexpected Java source repository")
    routes = route_inventory.get("routes")
    java_routes = route_inventory.get("java_routes")
    scenarios = behavior_catalog.get("scenarios")
    if not isinstance(routes, list) or not isinstance(java_routes, list) or not isinstance(scenarios, list):
        raise ValueError("route inventory and behavior catalog must contain routes arrays")

    scenarios_by_key: dict[tuple[str, str], dict[str, Any]] = {}
    behavior_ids: set[str] = set()
    for item in scenarios:
        if not isinstance(item, dict):
            raise ValueError("behavior catalog scenario must be an object")
        method, path = item.get("method"), item.get("path")
        if not isinstance(method, str) or not isinstance(path, str):
            raise ValueError("behavior catalog scenario requires method and path strings")
        key = (method, path)
        if key in scenarios_by_key:
            raise ValueError(f"behavior catalog contains duplicate route {key[0]} {key[1]}")
        behavior_id = item.get("behavior_id")
        if not isinstance(behavior_id, str) or not behavior_id or behavior_id in behavior_ids:
            raise ValueError("behavior catalog behavior_id is missing or duplicated")
        behavior_ids.add(behavior_id)
        scenarios_by_key[key] = item

    known_source_ids = {source_id(item) for item in java_routes if isinstance(item, dict)}
    if len(known_source_ids) != len(java_routes):
        raise ValueError("Java route inventory contains invalid or duplicate source identities")

    review_items: list[dict[str, Any]] = []
    seen_routes: set[tuple[str, str]] = set()
    observed_status_counts: dict[str, int] = {}
    for route in routes:
        if not isinstance(route, dict):
            raise ValueError("route inventory entry must be an object")
        method, path = route.get("method"), route.get("path")
        key = (method, path)
        if not isinstance(method, str) or not isinstance(path, str) or key in seen_routes:
            raise ValueError("route inventory contains an invalid or duplicated contract route")
        seen_routes.add(key)
        scenario = scenarios_by_key.get(key)
        if scenario is None:
            raise ValueError(f"behavior catalog is missing contract route {method} {path}")
        status = route.get("source_match_status")
        if not isinstance(status, str):
            raise ValueError(f"route source_match_status must be a string: {method} {path}")
        observed_status_counts[status] = observed_status_counts.get(status, 0) + 1
        route_sources = route.get("java_sources", [])
        if not isinstance(route_sources, list):
            raise ValueError(f"route java_sources must be an array: {method} {path}")
        candidates = []
        for candidate in route_sources:
            if not isinstance(candidate, dict):
                raise ValueError(f"invalid Java candidate for {method} {path}")
            candidate_id = source_id(candidate)
            if candidate_id not in known_source_ids:
                raise ValueError(f"candidate source is not present in java_routes: {method} {path}")
            candidates.append({
                "source_id": candidate_id,
                **source_identity(candidate),
            })
        if status == "EXACT_SOURCE_MATCH":
            if len(candidates) != 1:
                raise ValueError(f"exact route must have exactly one Java source: {method} {path}")
            continue
        if status not in ALLOWED_UNMATCHED:
            raise ValueError(f"unsupported source match status for {method} {path}: {status}")
        behavior_id = scenario["behavior_id"]
        review_items.append({
            "review_id": f"JAVA-SOURCE-{behavior_id}",
            "behavior_id": behavior_id,
            "method": method,
            "path": path,
            "contract_kind": route.get("contract_kind"),
            "source_match_status": status,
            "candidate_java_sources": candidates,
            "review_status": "PENDING",
            "decision": "PENDING",
            "matched_source_id": None,
            "rationale": None,
            "evidence": [],
            "reviewer": None,
            "decision_id": None,
            "reviewed_at": None,
        })

    inventory_summary = route_inventory.get("summary")
    if not isinstance(inventory_summary, dict):
        raise ValueError("route inventory summary is required")
    exact_count = observed_status_counts.get("EXACT_SOURCE_MATCH", 0)
    expected_summary = {
        "contract_routes": len(routes),
        "java_routes_discovered": len(java_routes),
        "exact_source_matches": exact_count,
        "template_shape_matches": observed_status_counts.get("TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER", 0),
        "ambiguous_matches": (
            observed_status_counts.get("AMBIGUOUS_SOURCE_MATCH", 0)
            + observed_status_counts.get("AMBIGUOUS_TEMPLATE_MATCH", 0)
        ),
        "java_source_not_found": observed_status_counts.get("JAVA_SOURCE_NOT_FOUND", 0),
    }
    for field, expected_value in expected_summary.items():
        if inventory_summary.get(field) != expected_value:
            raise ValueError(f"route inventory summary.{field} does not match its route entries")
    inventory_digest = canonical_sha256(route_inventory)
    catalog_digest = canonical_sha256(behavior_catalog)
    expected_review_count = len(routes) - exact_count
    if len(review_items) != expected_review_count:
        raise ValueError("not every non-exact contract route was added to the review queue")

    queue = {
        "schema_version": "1.0.0",
        "queue_id": "car-monit-api.java-route-source-review-queue",
        "source_repository": route_inventory["source_repository"],
        "source_revision": source_revision,
        "route_inventory_sha256": inventory_digest,
        "behavior_catalog_sha256": catalog_digest,
        "summary": {
            "contract_routes": len(routes),
            "exact_source_matches": exact_count,
            "review_required": len(review_items),
            "pending_reviews": len(review_items),
            "routes_with_candidates": sum(1 for item in review_items if item["candidate_java_sources"]),
            "routes_without_candidates": sum(1 for item in review_items if not item["candidate_java_sources"]),
        },
        "review_items": review_items,
        "policy": [
            "本队列只列出非 EXACT_SOURCE_MATCH 的路由，不自动匹配或批准。",
            "候选源码仅供人工导航；参数名称形状相似不代表业务语义等价。",
            "MAPPED_TO_JAVA_SOURCE 必须引用本次固定源码快照中存在的 source_id，并提供路径转换或业务映射证据。",
            "CONFIRMED_NOT_IMPLEMENTED 是被确认的语言实现缺口，仍然阻塞迁移等价性验收。",
            "源码来源裁决不等于行为 Oracle 审批，也不会启用任何测试场景。",
        ],
    }
    ledger_template = {
        "schema_version": "1.0.0",
        "ledger_id": "car-monit-api.java-route-source-review-ledger",
        "source_repository": queue["source_repository"],
        "source_revision": source_revision,
        "route_inventory_sha256": inventory_digest,
        "behavior_catalog_sha256": catalog_digest,
        "reviews": [
            {
                "review_id": item["review_id"],
                "behavior_id": item["behavior_id"],
                "method": item["method"],
                "path": item["path"],
                "decision": "PENDING",
                "matched_source_id": None,
                "rationale": None,
                "evidence": [],
                "reviewer": None,
                "decision_id": None,
                "reviewed_at": None,
            }
            for item in review_items
        ],
    }
    return queue, ledger_template


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--behavior-catalog", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--ledger-template-output", required=True)
    args = parser.parse_args()
    try:
        inventory = json.loads(Path(args.route_inventory).read_text(encoding="utf-8"))
        catalog = json.loads(Path(args.behavior_catalog).read_text(encoding="utf-8"))
        queue, ledger = build_review_queue(inventory, catalog)
        for path, value in (
            (Path(args.output), queue),
            (Path(args.ledger_template_output), ledger),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        summary = queue["summary"]
        print("JAVA_ROUTE_SOURCE_REVIEW_QUEUE_OK " + " ".join(
            f"{key}={value}" for key, value in summary.items()
        ))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
