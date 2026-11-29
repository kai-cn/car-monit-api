#!/usr/bin/env python3
"""为 Java 路由来源缺口生成仅供人工复核的静态候选排序。"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from difflib import SequenceMatcher
from pathlib import Path
from typing import Any

import validate_java_route_source_ledger

STATUSES = {"JAVA_SOURCE_NOT_FOUND", "TEMPLATE_SHAPE_MATCH", "AMBIGUOUS_MATCH"}


def canonical_sha256(value: Any) -> str:
    """按稳定 JSON 表示生成摘要。"""
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def tokens(value: str) -> set[str]:
    """拆分路径、驼峰方法名和控制器名中的语义词元。"""
    expanded = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", value)
    return set(re.findall(r"[a-z0-9]+", expanded.lower()))


def _token_coverage(expected: set[str], observed: set[str]) -> float:
    if not expected:
        return 0.0
    return len(expected & observed) / len(expected)


def _candidate_score(contract: dict[str, Any], candidate: dict[str, Any]) -> tuple[float, list[str]]:
    method = contract.get("method")
    candidate_method = candidate.get("method")
    if candidate_method not in {method, "ANY"}:
        return 0.0, []

    contract_path = contract.get("path", "")
    candidate_path = candidate.get("path", "")
    path_ratio = SequenceMatcher(None, contract_path.lower(), candidate_path.lower()).ratio()
    expected_tokens = tokens(contract_path)
    observed_tokens = (
        tokens(candidate_path)
        | tokens(candidate.get("method_name", ""))
        | tokens(candidate.get("controller", ""))
    )
    token_coverage = _token_coverage(expected_tokens, observed_tokens)
    method_factor = 1.0 if candidate_method == method else 0.6
    score = (0.55 * path_ratio + 0.35 * token_coverage + 0.10 * method_factor)
    reasons = [
        f"path_sequence_similarity={path_ratio:.3f}",
        f"contract_token_coverage={token_coverage:.3f}",
        "http_method=exact" if candidate_method == method else "http_method=ANY",
    ]
    return round(score, 6), reasons


def _source_evidence(source: dict[str, Any], backend_root: Path | None,
                     repository: str, revision: str) -> dict[str, Any]:
    """为候选源码生成固定提交的文件摘要和可审查永久链接。"""
    relative = source.get("source_file")
    line = source.get("source_line")
    if backend_root is None:
        return {
            "source_file_sha256": None,
            "source_permalink": None,
            "source_evidence_status": "NOT_CAPTURED",
        }
    if (not isinstance(relative, str) or not relative or Path(relative).is_absolute()
            or "\\" in relative or ".." in Path(relative).parts):
        raise ValueError("candidate source_file must be a safe repository-relative path")
    root = backend_root.resolve()
    path = (root / relative).resolve()
    if root not in path.parents or not path.is_file():
        raise ValueError(f"candidate source file is missing under pinned backend root: {relative}")
    if not isinstance(line, int) or isinstance(line, bool) or line < 1:
        raise ValueError(f"candidate source line is invalid: {relative}")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    permalink = f"https://github.com/{repository}/blob/{revision}/{relative}#L{line}"
    return {
        "source_file_sha256": digest,
        "source_permalink": permalink,
        "source_evidence_status": "PINNED_FILE_VERIFIED",
    }


def build_report(route_inventory: dict[str, Any], review_queue: dict[str, Any],
                 top_k: int = 5, backend_root: Path | None = None) -> dict[str, Any]:
    """输出排序候选，不改变来源审查状态，也不授予映射审批。"""
    if not isinstance(route_inventory, dict) or not isinstance(review_queue, dict):
        raise ValueError("route inventory and review queue must be JSON objects")
    if route_inventory.get("schema_version") != "1.0.0":
        raise ValueError("route inventory schema_version must be 1.0.0")
    if review_queue.get("schema_version") != "1.0.0":
        raise ValueError("review queue schema_version must be 1.0.0")
    if (route_inventory.get("source_repository") != review_queue.get("source_repository")
            or route_inventory.get("source_revision") != review_queue.get("source_revision")
            or review_queue.get("route_inventory_sha256") != canonical_sha256(route_inventory)):
        raise ValueError("review queue does not match the current pinned route inventory")
    if not isinstance(top_k, int) or isinstance(top_k, bool) or not 1 <= top_k <= 20:
        raise ValueError("top_k must be an integer from 1 to 20")

    java_routes = route_inventory.get("java_routes")
    review_items = review_queue.get("review_items")
    if not isinstance(java_routes, list) or not isinstance(review_items, list):
        raise ValueError("route inventory java_routes and review_queue review_items must be arrays")
    if any(not isinstance(item, dict) for item in java_routes + review_items):
        raise ValueError("Java routes and review items must contain only objects")

    results = []
    for item in review_items:
        status = item.get("source_match_status")
        if status not in STATUSES:
            raise ValueError(f"{item.get('review_id')}: unsupported source_match_status")
        candidates = []
        for source in java_routes:
            score, reasons = _candidate_score(item, source)
            if score <= 0:
                continue
            candidates.append({
                "score": score,
                "similarity_band": "HIGH_SIMILARITY" if score >= 0.80 else "MEDIUM_SIMILARITY" if score >= 0.60 else "LOW_SIMILARITY",
                "matched_source_id": validate_java_route_source_ledger.source_id(source),
                **_source_evidence(
                    source, backend_root, route_inventory["source_repository"],
                    route_inventory["source_revision"]
                ),
                "method": source.get("method"),
                "path": source.get("path"),
                "source_file": source.get("source_file"),
                "package": source.get("package"),
                "controller": source.get("controller"),
                "method_name": source.get("method_name"),
                "source_line": source.get("source_line"),
                "mapping_annotation": source.get("mapping_annotation"),
                "reasons": reasons,
            })
        candidates.sort(
            key=lambda value: (
                -value["score"], value.get("source_file") or "",
                value.get("source_line") or 0, value.get("method_name") or ""
            )
        )
        selected = candidates[:top_k]
        ambiguous = (
            len(selected) > 1
            and selected[0]["score"] - selected[1]["score"] < 0.05
        )
        results.append({
            "review_id": item.get("review_id"),
            "behavior_id": item.get("behavior_id"),
            "method": item.get("method"),
            "path": item.get("path"),
            "source_match_status": status,
            "review_status": "PENDING",
            "candidate_count": len(candidates),
            "top_candidates": selected,
            "top_candidates_ambiguous": ambiguous,
            "decision_effect": "NONE_SUGGESTIONS_ONLY",
        })

    results.sort(key=lambda value: value.get("review_id") or "")
    counts = {
        "review_items": len(results),
        "items_with_candidates": sum(item["candidate_count"] > 0 for item in results),
        "items_without_candidates": sum(item["candidate_count"] == 0 for item in results),
        "high_similarity_top_candidate": sum(
            bool(item["top_candidates"]) and item["top_candidates"][0]["similarity_band"] == "HIGH_SIMILARITY"
            for item in results
        ),
        "ambiguous_top_candidates": sum(item["top_candidates_ambiguous"] for item in results),
        "still_pending": sum(item["review_status"] == "PENDING" for item in results),
        "approved_mappings": 0,
    }
    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.java-route-source-triage",
        "status": "SUGGESTIONS_ONLY",
        "source_repository": route_inventory["source_repository"],
        "source_revision": route_inventory["source_revision"],
        "route_inventory_sha256": canonical_sha256(route_inventory),
        "review_queue_sha256": canonical_sha256(review_queue),
        "summary": counts,
        "policy": [
            "Candidates are lexical/static hints, not proof of route equivalence.",
            "No candidate is automatically selected, mapped, approved or promoted.",
            "Review status remains PENDING until the source review ledger contains independently verified evidence.",
            "Verify gateway rewrites, class-level mappings, method mappings, authorization and runtime deployment before making a decision."
        ],
        "reviews": results,
    }


def render_markdown(report: dict[str, Any]) -> str:
    """生成便于维护者逐条浏览的候选审查清单。"""
    summary = report["summary"]
    lines = [
        "# Java Route Source Triage",
        "",
        f"- Status: **{report['status']}**",
        f"- Pinned backend revision: `{report['source_revision']}`",
        f"- Review items: {summary['review_items']}",
        f"- Items with candidates: {summary['items_with_candidates']}",
        f"- High-similarity top candidates: {summary['high_similarity_top_candidate']}",
        f"- Ambiguous top candidates: {summary['ambiguous_top_candidates']}",
        f"- Approved mappings: {summary['approved_mappings']}",
        "",
        "> This is a suggestions-only review aid. Every item remains PENDING; similarity is not proof of route equivalence.",
        "",
        "| Review | Contract route | Candidate Java route | Score | Source evidence |",
        "| --- | --- | --- | ---: | --- |",
    ]
    for item in report["reviews"]:
        candidates = item["top_candidates"]
        if candidates:
            candidate = candidates[0]
            source_link = (
                f"[{candidate['controller']}.{candidate['method_name']}]"
                f"({candidate['source_permalink']})"
                if candidate.get("source_permalink") else
                f"{candidate.get('source_file')}:{candidate.get('source_line')}"
            )
            candidate_route = f"{candidate['method']} {candidate['path']}"
            score = f"{candidate['score']:.3f} {candidate['similarity_band']}",
        else:
            candidate_route = "No static candidate"
            source_link = "—"
            score = "—"
        contract = f"{item['method']} {item['path']}".replace("|", "\\|")
        candidate_route = candidate_route.replace("|", "\\|")
        lines.append(
            f"| {item['review_id']} | {contract} | {candidate_route} | {score} | {source_link} |"
        )
    lines.extend([
        "",
        "## Review policy",
        "",
        "- Do not change a review to MAPPED_TO_JAVA_SOURCE based on score alone.",
        "- Verify class-level and method-level mappings, gateway rewrites, parameters, authorization and deployed revision.",
        "- Use the candidate's stable `matched_source_id` only after verifying the exact source mapping.",
        "- Submit the final decision, rationale, reviewer, decision ID, timezone-aware timestamp and source evidence through the P20 source review ledger.",
        "",
    ])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--review-queue", required=True)
    parser.add_argument("--top-k", type=int, default=5)
    parser.add_argument("--backend-root", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--markdown-output", required=True)
    args = parser.parse_args()
    try:
        inventory = json.loads(Path(args.route_inventory).read_text(encoding="utf-8"))
        queue = json.loads(Path(args.review_queue).read_text(encoding="utf-8"))
        report = build_report(inventory, queue, args.top_k, Path(args.backend_root))
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        markdown_output = Path(args.markdown_output)
        markdown_output.parent.mkdir(parents=True, exist_ok=True)
        markdown_output.write_text(render_markdown(report), encoding="utf-8")
        summary = report["summary"]
        print("JAVA_ROUTE_SOURCE_TRIAGE_OK " + " ".join(
            f"{key}={value}" for key, value in summary.items()
        ))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
