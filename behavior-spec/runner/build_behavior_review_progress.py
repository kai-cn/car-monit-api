#!/usr/bin/env python3
"""将 P20/P21/P22 审批状态叠加到人工审查工作包，生成逐路由进度看板。"""
from __future__ import annotations
import argparse,hashlib,json,sys
from pathlib import Path
from typing import Any

def canonical_sha256(value:Any)->str:
    raw=json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()

def load_json(path:str)->dict[str,Any]:
    try:value=json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError,UnicodeError,json.JSONDecodeError) as exc:raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None
    if not isinstance(value,dict):raise ValueError(f"{path} must contain a JSON object")
    return value

def index_reviews(ledger:dict[str,Any],label:str)->dict[str,dict[str,Any]]:
    entries=ledger.get("reviews")
    if not isinstance(entries,list):raise ValueError(f"{label} ledger reviews must be an array")
    result={}
    for i,item in enumerate(entries):
        if not isinstance(item,dict) or not isinstance(item.get("behavior_id"),str):
            raise ValueError(f"{label} ledger reviews[{i}] is invalid")
        bid=item["behavior_id"]
        if bid in result:raise ValueError(f"{label} ledger contains duplicate behavior_id {bid}")
        if item.get("decision") not in {"PENDING","APPROVED","REJECTED"}:
            raise ValueError(f"{label} ledger has invalid decision for {bid}")
        result[bid]=item
    return result

def decision_metadata(entry:dict[str,Any],record_field:str|None=None)->dict[str,Any]:
    record=entry.get(record_field) if record_field else None
    if not isinstance(record,dict):record={}
    if record_field:
        evidence=record.get("evidence",[])
        evidence_count=len(evidence) if isinstance(evidence,list) else 0
    else:
        # Java source-review report is already validated and exposes its evidence count.
        evidence_count=entry.get("evidence_count",0)
    rationale=record.get("rationale",entry.get("rationale"))
    rejection_reason=record.get("rejection_reason",entry.get("rejection_reason"))
    return {
        "reviewer":record.get("reviewer",entry.get("reviewer")),
        "decision_id":record.get("decision_id",entry.get("decision_id")),
        "reviewed_at":record.get("reviewed_at",record.get("approved_at",entry.get("reviewed_at",entry.get("approved_at")))),
        # Never export free-form reviewer text: it may contain evidence URLs or business/request data.
        "rationale_provided":isinstance(rationale,str) and bool(rationale.strip()),
        "rejection_reason_provided":isinstance(rejection_reason,str) and bool(rejection_reason.strip()),
        "evidence_count":evidence_count
    }

def validate_report_identity(report:dict[str,Any],report_id:str,packet:dict[str,Any],label:str)->None:
    if report.get("schema_version")!="1.0.0" or report.get("report_id")!=report_id:
        raise ValueError(f"{label} report identity is invalid")
    if report.get("source_repository")!=packet.get("source_repository") or report.get("source_revision")!=packet.get("source_revision"):
        raise ValueError(f"{label} report is not bound to the review packet source revision")

def build_progress(packet:dict[str,Any],source_report:dict[str,Any],oracle_report:dict[str,Any],
                   oracle_ledger:dict[str,Any],oracle_candidate:dict[str,Any],
                   historical_report:dict[str,Any],historical_ledger:dict[str,Any],
                   historical_candidate:dict[str,Any])->tuple[dict[str,Any],str]:
    """校验三阶段报告与台账摘要，再将真实决策覆盖到逐路由工作包。"""
    if packet.get("schema_version")!="1.0.0" or packet.get("packet_id")!="car-monit-api.behavior-review-packet":
        raise ValueError("behavior review packet identity is invalid")
    packet_digest=packet.get("packet_sha256")
    unsigned_packet={key:value for key,value in packet.items() if key!="packet_sha256"}
    if not isinstance(packet_digest,str) or packet_digest!=canonical_sha256(unsigned_packet):
        raise ValueError("behavior review packet digest is stale or invalid")
    validate_report_identity(source_report,"car-monit-api.java-route-source-review-report",packet,"Java source review")
    validate_report_identity(oracle_report,"car-monit-api.oracle-approval-report",packet,"Oracle approval")
    validate_report_identity(historical_report,"car-monit-api.historical-promotion-report",packet,"historical promotion")
    digests=packet.get("input_digests",{})
    if digests.get("java_source_review_report_sha256")!=canonical_sha256(source_report):
        raise ValueError("Java source review report digest does not match review packet")
    if source_report.get("route_inventory_sha256")!=digests.get("route_inventory_sha256"):
        raise ValueError("Java source report route inventory digest does not match review packet")
    if source_report.get("behavior_catalog_sha256")!=digests.get("behavior_catalog_sha256"):
        raise ValueError("Java source report behavior catalog digest does not match review packet")
    if oracle_report.get("route_inventory_sha256")!=digests.get("route_inventory_sha256"):
        raise ValueError("Oracle report route inventory digest does not match review packet")
    if oracle_report.get("service_trace_sha256")!=digests.get("service_trace_sha256"):
        raise ValueError("Oracle report service trace digest does not match review packet")
    if oracle_report.get("oracle_queue_sha256")!=digests.get("oracle_review_queue_sha256"):
        raise ValueError("Oracle report queue digest does not match review packet")
    if oracle_report.get("behavior_catalog_sha256")!=digests.get("behavior_catalog_sha256"):
        raise ValueError("Oracle report behavior catalog digest does not match review packet")
    if oracle_report.get("normalized_ledger_sha256")!=canonical_sha256(oracle_ledger):
        raise ValueError("Oracle report normalized ledger digest is stale")
    if oracle_report.get("source_review_report_sha256")!=canonical_sha256(source_report):
        raise ValueError("Oracle report is not bound to the current Java source review report")
    if historical_report.get("historical_seeds_sha256")!=digests.get("historical_seeds_sha256"):
        raise ValueError("historical report seeds digest does not match review packet")
    if historical_report.get("historical_drafts_sha256")!=digests.get("historical_drafts_sha256"):
        raise ValueError("historical report drafts digest does not match review packet")
    if historical_report.get("route_inventory_sha256")!=digests.get("route_inventory_sha256"):
        raise ValueError("historical report route inventory digest does not match review packet")
    if historical_report.get("behavior_catalog_sha256")!=digests.get("behavior_catalog_sha256"):
        raise ValueError("historical report behavior catalog digest does not match review packet")
    if historical_report.get("source_review_report_sha256")!=canonical_sha256(source_report):
        raise ValueError("historical report is not bound to the current source review report")
    if historical_report.get("oracle_approval_report_sha256")!=canonical_sha256(oracle_report):
        raise ValueError("historical report is not bound to the current Oracle approval report")
    if historical_report.get("oracle_candidate_catalog_sha256")!=canonical_sha256(oracle_candidate):
        raise ValueError("historical report Oracle candidate catalog digest is stale")
    if historical_report.get("normalized_ledger_sha256")!=canonical_sha256(historical_ledger):
        raise ValueError("historical report normalized ledger digest is stale")
    if historical_report.get("candidate_catalog_sha256")!=canonical_sha256(historical_candidate):
        raise ValueError("historical report candidate catalog digest is stale")
    if oracle_report.get("candidate_catalog_sha256")!=canonical_sha256(oracle_candidate):
        raise ValueError("Oracle report candidate catalog digest is stale")
    if oracle_ledger.get("ledger_id")!="car-monit-api.oracle-approval-ledger":
        raise ValueError("Oracle ledger identity is invalid")
    if oracle_ledger.get("source_revision")!=packet.get("source_revision"):
        raise ValueError("Oracle ledger source revision is stale")
    source_reviews=source_report.get("reviews")
    if not isinstance(source_reviews,list):raise ValueError("Java source report reviews must be an array")
    source_by_id={}
    for item in source_reviews:
        if not isinstance(item,dict) or not isinstance(item.get("behavior_id"),str):raise ValueError("Java source review entry is invalid")
        if item["behavior_id"] in source_by_id:raise ValueError("duplicate Java source review behavior_id")
        source_by_id[item["behavior_id"]]=item
    oracle_by_id=index_reviews(oracle_ledger,"Oracle")
    history_by_id=index_reviews(historical_ledger,"historical")
    routes=packet.get("routes")
    if not isinstance(routes,list):raise ValueError("review packet routes must be an array")
    oracle_summary=oracle_report.get("summary")
    source_summary=source_report.get("summary")
    history_summary=historical_report.get("summary")
    if not all(isinstance(x,dict) for x in (oracle_summary,source_summary,history_summary)):
        raise ValueError("one or more review report summaries are missing")
    source_counts={
        "PENDING":sum(item.get("review_status")=="PENDING" for item in source_reviews),
        "MAPPED_TO_JAVA_SOURCE":sum(item.get("review_status")=="MAPPED_TO_JAVA_SOURCE" for item in source_reviews),
        "CONFIRMED_NOT_IMPLEMENTED":sum(item.get("review_status")=="CONFIRMED_NOT_IMPLEMENTED" for item in source_reviews)
    }
    if len(source_reviews)!=source_summary.get("reviews_total") or source_counts["PENDING"]!=source_summary.get("reviews_pending") or source_counts["MAPPED_TO_JAVA_SOURCE"]!=source_summary.get("mapped_to_java_source") or source_counts["CONFIRMED_NOT_IMPLEMENTED"]!=source_summary.get("confirmed_not_implemented"):
        raise ValueError("Java source review report counters do not match review entries")
    oracle_counts={state:sum(item.get("decision")==state for item in oracle_by_id.values()) for state in ("PENDING","APPROVED","REJECTED")}
    if len(oracle_by_id)!=oracle_summary.get("reviews_total") or oracle_counts["PENDING"]!=oracle_summary.get("reviews_pending") or oracle_counts["APPROVED"]!=oracle_summary.get("approved_scenarios") or oracle_counts["REJECTED"]!=oracle_summary.get("rejected_reviews"):
        raise ValueError("Oracle approval report counters do not match normalized ledger")
    history_counts={state:sum(item.get("decision")==state for item in history_by_id.values()) for state in ("PENDING","APPROVED","REJECTED")}
    if len(history_by_id)!=history_summary.get("draft_total") or history_counts["PENDING"]!=history_summary.get("pending_total") or history_counts["APPROVED"]!=history_summary.get("approved_total") or history_counts["REJECTED"]!=history_summary.get("rejected_total"):
        raise ValueError("historical promotion report counters do not match normalized ledger")
    blocked_pending_count=sum(
        item.get("decision")=="PENDING"
        and isinstance(item.get("blocking_reasons"),list)
        and bool(item.get("blocking_reasons"))
        for item in history_by_id.values()
    )
    if history_summary.get("blocked_pending_total")!=blocked_pending_count:
        raise ValueError("historical promotion report blocked pending count does not match normalized ledger blocking_reasons")
    oracle_candidate_ids={item.get("behavior_id") for item in oracle_candidate.get("scenarios",[]) if isinstance(item,dict)}
    if oracle_candidate_ids!={bid for bid,item in oracle_by_id.items() if item.get("decision")=="APPROVED"}:
        raise ValueError("Oracle candidate catalog IDs do not match approved ledger decisions")
    history_candidate_ids={item.get("behavior_id") for item in historical_candidate.get("scenarios",[]) if isinstance(item,dict)}
    expected_history_ids={item["behavior_id"] for item in history_by_id.values() if item.get("decision")=="APPROVED"}
    if not {item.get("behavior_id") for item in oracle_candidate.get("scenarios",[]) if isinstance(item,dict)}.issubset(history_candidate_ids):
        raise ValueError("historical candidate catalog dropped parent Oracle candidates")
    if history_candidate_ids-{item.get("behavior_id") for item in oracle_candidate.get("scenarios",[]) if isinstance(item,dict)}!=expected_history_ids:
        raise ValueError("historical candidate IDs do not match approved historical ledger decisions")
    route_results=[]
    for route in routes:
        item=dict(route)
        bid=item.get("behavior_id")
        source=source_by_id.get(bid)
        oracle=oracle_by_id.get(bid)
        if oracle is None:raise ValueError(f"Oracle ledger is missing Golden Route {bid}")
        item["java_source_review_state"]=(
            "EXACT_SOURCE_MATCH" if item.get("java_source_match_status")=="EXACT_SOURCE_MATCH"
            else source.get("review_status","PENDING") if source else "MISSING_REVIEW"
        )
        item["java_source_review"]=decision_metadata(source) if source else None
        item["oracle_decision"]=oracle.get("decision")
        item["oracle_review_state"]=oracle.get("decision")
        item["oracle_review"]=decision_metadata(oracle,"approval")
        item["historical_cases"]=[]
        for history in route.get("historical_cases",[]):
            history_item=dict(history);decision=history_by_id.get(history_item.get("behavior_id"))
            if decision is None:raise ValueError("historical ledger is missing "+str(history_item.get("behavior_id")))
            history_item["promotion_state"]=decision.get("decision")
            history_item["review_blockers"]=decision.get("blocking_reasons",[])
            history_item["review_attribution"]=decision_metadata(decision,"review")
            item["historical_cases"].append(history_item)
        route_results.append(item)
    orphan_results=[]
    for orphan in packet.get("unmapped_historical_cases",[]):
        item=dict(orphan);decision=history_by_id.get(item.get("behavior_id"))
        if decision is None:raise ValueError("historical ledger is missing orphan "+str(item.get("behavior_id")))
        item["promotion_state"]=decision.get("decision")
        item["review_blockers"]=decision.get("blocking_reasons",[])
        item["review_attribution"]=decision_metadata(decision,"review")
        orphan_results.append(item)
    if len(history_by_id)!=sum(len(item.get("historical_cases",[])) for item in route_results)+len(orphan_results):
        raise ValueError("review packet does not represent every historical ledger entry")
    summary={
        "golden_routes":len(route_results),
        "java_source_reviews_pending":source_counts["PENDING"],
        "java_source_mapped":source_counts["MAPPED_TO_JAVA_SOURCE"],
        "java_source_confirmed_absent":source_counts["CONFIRMED_NOT_IMPLEMENTED"],
        "oracle_pending":oracle_counts["PENDING"],"oracle_approved":oracle_counts["APPROVED"],
        "oracle_rejected":oracle_counts["REJECTED"],
        "historical_pending":history_counts["PENDING"],"historical_approved":history_counts["APPROVED"],
        "historical_rejected":history_counts["REJECTED"],
        "historical_unmapped":len(orphan_results),
        "historical_blocked_pending":blocked_pending_count
    }
    progress={
        "schema_version":"1.0.0","report_id":"car-monit-api.behavior-review-progress",
        "source_repository":packet["source_repository"],"source_revision":packet["source_revision"],
        "review_packet_sha256":canonical_sha256(packet),
        "source_review_report_sha256":canonical_sha256(source_report),
        "oracle_approval_report_sha256":canonical_sha256(oracle_report),
        "historical_promotion_report_sha256":canonical_sha256(historical_report),
        "oracle_ledger_sha256":canonical_sha256(oracle_ledger),
        "historical_ledger_sha256":canonical_sha256(historical_ledger),
        "summary":summary,"routes":route_results,"unmapped_historical_cases":orphan_results
    }
    markdown=render_markdown(progress)
    progress["progress_sha256"]=canonical_sha256(progress)
    markdown+="\n\n进度报告 SHA-256："+progress["progress_sha256"]+"\n"
    return progress,markdown

def render_markdown(progress:dict[str,Any])->str:
    s=progress["summary"]
    lines=["# 行为基准审查进度","",f"- Java 源码提交：{progress['source_revision']}",
        f"- Golden Routes：{s['golden_routes']}",f"- Java 来源待审：{s['java_source_reviews_pending']}",
        f"- Java 来源已映射：{s['java_source_mapped']}",f"- Java 确认缺失：{s['java_source_confirmed_absent']}",
        f"- Oracle 待审/批准/拒绝：{s['oracle_pending']} / {s['oracle_approved']} / {s['oracle_rejected']}",
        f"- 历史待审/批准/拒绝：{s['historical_pending']} / {s['historical_approved']} / {s['historical_rejected']}",
        f"- 历史未映射：{s['historical_unmapped']}","","| Behavior ID | Route | Java source | Source reviewer | Oracle | Oracle reviewer | Historical cases / reviewers |",
        "|---|---|---|---|---|---|---:|"]
    for route in progress["routes"]:
        source_review=route.get("java_source_review") or {}
        oracle_review=route.get("oracle_review") or {}
        history_attribution=", ".join("{}: {}".format(item['behavior_id'],(item.get('review_attribution') or {}).get('reviewer') or '-') for item in route['historical_cases']) or "-"
        lines.append(f"| {route['behavior_id']} | {route['method']} {route['path']} | {route['java_source_review_state']} | {source_review.get('reviewer') or '-'} | {route['oracle_decision']} | {oracle_review.get('reviewer') or '-'} | {history_attribution} |")
    if progress["unmapped_historical_cases"]:
        lines.extend(["","## 未映射历史用例","","| Historical ID | Route | Route review | Decision | Reviewer |","|---|---|---|---|---|"])
        for item in progress["unmapped_historical_cases"]:
            reviewer=(item.get('review_attribution') or {}).get('reviewer') or '-'
            lines.append(f"| {item['behavior_id']} | {item['unmatched_method']} {item['unmatched_path']} | {item['route_review']} | {item['promotion_state']} | {reviewer} |")
    lines.extend(["","## 审批原则","","- PENDING 不代表默认批准。",
        "- Java 来源已映射不代表 Oracle 已批准。",
        "- 候选目录不会自动成为活动执行目录。",
        "- 历史用例必须先满足父级 Oracle 和 Java 来源前置条件。",""])
    return "\n".join(lines)

def main()->int:
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ("review-packet","source-review-report","oracle-approval-report","oracle-ledger",
                 "oracle-candidate","historical-promotion-report","historical-ledger",
                 "historical-candidate","json-output","markdown-output"):
        parser.add_argument("--"+name,required=True)
    a=parser.parse_args()
    try:
        progress,markdown=build_progress(load_json(a.review_packet),load_json(a.source_review_report),
            load_json(a.oracle_approval_report),load_json(a.oracle_ledger),load_json(a.oracle_candidate),
            load_json(a.historical_promotion_report),load_json(a.historical_ledger),load_json(a.historical_candidate))
        for filename,content in ((a.json_output,json.dumps(progress,ensure_ascii=False,indent=2)+"\n"),(a.markdown_output,markdown)):
            path=Path(filename);path.parent.mkdir(parents=True,exist_ok=True);path.write_text(content,encoding="utf-8")
        print("BEHAVIOR_REVIEW_PROGRESS_OK "+" ".join(f"{k}={v}" for k,v in progress["summary"].items()))
        return 0
    except (OSError,UnicodeError,json.JSONDecodeError,ValueError) as exc:
        print(f"ERROR: {exc}",file=sys.stderr);return 2

if __name__=="__main__":raise SystemExit(main())
