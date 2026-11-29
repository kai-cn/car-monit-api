#!/usr/bin/env python3
"""生成绑定源码与审核队列摘要的人工审查工作包，不生成或批准业务 Oracle。"""
from __future__ import annotations
import argparse,hashlib,json,sys
from pathlib import Path
from typing import Any

def canonical_sha256(value:Any)->str:
    """按稳定 JSON 编码计算 SHA-256。"""
    raw=json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()

def load_json(path:str)->dict[str,Any]:
    try:value=json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError,UnicodeError,json.JSONDecodeError) as exc:raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None
    if not isinstance(value,dict):raise ValueError(f"{path} must contain a JSON object")
    return value

def unique_by(items:Any,fields:tuple[str,...],label:str)->dict[tuple[Any,...],dict[str,Any]]:
    if not isinstance(items,list):raise ValueError(f"{label} must be an array")
    result={}
    for index,item in enumerate(items):
        if not isinstance(item,dict):raise ValueError(f"{label}[{index}] must be an object")
        key=tuple(item.get(field) for field in fields)
        if any(not isinstance(v,str) or not v for v in key):raise ValueError(f"{label}[{index}] has an invalid route key")
        if key in result:raise ValueError(f"{label} contains duplicate route {key}")
        result[key]=item
    return result

def build_review_packet(route_inventory:dict[str,Any],behavior_catalog:dict[str,Any],service_trace:dict[str,Any],source_queue:dict[str,Any],source_report:dict[str,Any],oracle_queue:dict[str,Any],historical_drafts:dict[str,Any],historical_seeds:dict[str,Any])->tuple[dict[str,Any],str]:
    """把来源裁决、Oracle 审查和历史草稿整理为可分派的证据索引。"""
    if route_inventory.get("schema_version")!="1.0.0":raise ValueError("route inventory schema_version must be 1.0.0")
    revision,repository=route_inventory.get("source_revision"),route_inventory.get("source_repository")
    if not isinstance(revision,str) or len(revision)!=40 or any(ch not in "0123456789abcdef" for ch in revision):raise ValueError("route inventory must pin a full lowercase source revision")
    if repository!="kai-cn/car-monit-backend":raise ValueError("unexpected Java source repository")
    for label,value in (("service trace",service_trace),("source review queue",source_queue),("Oracle review queue",oracle_queue)):
        if value.get("source_revision")!=revision or value.get("source_repository")!=repository:raise ValueError(f"{label} is not bound to the pinned Java source revision")
    if source_queue.get("queue_id")!="car-monit-api.java-route-source-review-queue":raise ValueError("Java source review queue identity is invalid")
    if oracle_queue.get("queue_id")!="car-monit-api.behavior-oracle-review-queue":raise ValueError("Oracle review queue identity is invalid")
    if source_queue.get("route_inventory_sha256")!=canonical_sha256(route_inventory):raise ValueError("Java source review queue is stale for the route inventory")
    if source_queue.get("behavior_catalog_sha256")!=canonical_sha256(behavior_catalog):raise ValueError("Java source review queue is stale for the behavior catalog")
    if source_report.get("schema_version")!="1.0.0" or source_report.get("report_id")!="car-monit-api.java-route-source-review-report":
        raise ValueError("Java source review report identity is invalid")
    if source_report.get("source_repository")!=repository or source_report.get("source_revision")!=revision:
        raise ValueError("Java source review report is not bound to the pinned Java source revision")
    if source_report.get("route_inventory_sha256")!=canonical_sha256(route_inventory):
        raise ValueError("Java source review report is stale for the route inventory")
    if source_report.get("behavior_catalog_sha256")!=canonical_sha256(behavior_catalog):
        raise ValueError("Java source review report is stale for the behavior catalog")
    if source_report.get("status")=="INVALID" or source_report.get("errors"):
        raise ValueError("Java source review report is invalid")
    
    routes=unique_by(route_inventory.get("routes"),("method","path"),"route inventory routes")
    behavior_routes=unique_by(behavior_catalog.get("scenarios"),("method","path"),"behavior catalog scenarios")
    if set(routes)!=set(behavior_routes):
        raise ValueError("Java route inventory and behavior catalog route sets differ")
    traces=unique_by(service_trace.get("routes"),("method","path"),"service trace routes")
    oracle_items=unique_by(oracle_queue.get("oracle_review_queue"),("method","path"),"Oracle review queue")
    if set(traces)!=set(routes):raise ValueError("service trace route set does not match Java route inventory")
    if set(oracle_items)!=set(routes):raise ValueError("Oracle review queue route set does not match Java route inventory")
    source_items=source_queue.get("review_items")
    if not isinstance(source_items,list):raise ValueError("Java source review queue review_items must be an array")
    source_by_behavior={}
    for index,item in enumerate(source_items):
        if not isinstance(item,dict) or not isinstance(item.get("behavior_id"),str):raise ValueError(f"source review item {index} is invalid")
        if item["behavior_id"] in source_by_behavior:raise ValueError("Java source review queue contains duplicate behavior IDs")
        behavior_key=next((key for key,value in behavior_routes.items() if value.get("behavior_id")==item["behavior_id"]),None)
        if behavior_key is None or (item.get("method"),item.get("path"))!=behavior_key:
            raise ValueError("Java source review item does not match behavior catalog method/path")
        if routes[behavior_key].get("source_match_status")=="EXACT_SOURCE_MATCH":
            raise ValueError("Java source review queue must not include exact-match routes")
        source_by_behavior[item["behavior_id"]]=item
    source_report_items={key[0]:value for key,value in unique_by(source_report.get("reviews"),("behavior_id",),"validated Java source report reviews").items()}
    if set(source_report_items)!=set(source_by_behavior):
        raise ValueError("validated Java source report review IDs do not match the source review queue")
    source_report_counts={
        "PENDING":sum(item.get("review_status")=="PENDING" for item in source_report_items.values()),
        "MAPPED_TO_JAVA_SOURCE":sum(item.get("review_status")=="MAPPED_TO_JAVA_SOURCE" for item in source_report_items.values()),
        "CONFIRMED_NOT_IMPLEMENTED":sum(item.get("review_status")=="CONFIRMED_NOT_IMPLEMENTED" for item in source_report_items.values())
    }
    source_summary=source_report.get("summary")
    if not isinstance(source_summary,dict):
        raise ValueError("validated Java source report summary is missing")
    if (source_summary.get("reviews_total")!=len(source_report_items)
            or source_summary.get("reviews_pending")!=source_report_counts["PENDING"]
            or source_summary.get("mapped_to_java_source")!=source_report_counts["MAPPED_TO_JAVA_SOURCE"]
            or source_summary.get("confirmed_not_implemented")!=source_report_counts["CONFIRMED_NOT_IMPLEMENTED"]):
        raise ValueError("validated Java source report counters do not match its review entries")
    for bid,item in source_report_items.items():
        queue_item=source_by_behavior[bid]
        if (item.get("method"),item.get("path"))!=(queue_item.get("method"),queue_item.get("path")):
            raise ValueError("validated Java source report route does not match the source review queue")
        if item.get("source_match_status")!=queue_item.get("source_match_status"):
            raise ValueError("validated Java source report mapping status does not match the source review queue")
        if item.get("review_status") not in {"PENDING","MAPPED_TO_JAVA_SOURCE","CONFIRMED_NOT_IMPLEMENTED"}:
            raise ValueError("validated Java source report contains an invalid review status")
    scenarios,seeds=historical_drafts.get("scenarios"),historical_seeds.get("cases")
    if not isinstance(scenarios,list) or not isinstance(seeds,list):raise ValueError("historical drafts and seeds must contain scenarios/cases arrays")
    seed_by_case={}
    for index,item in enumerate(seeds):
        if not isinstance(item,dict) or not isinstance(item.get("historical_case_id"),str):raise ValueError(f"historical seed {index} is invalid")
        if item["historical_case_id"] in seed_by_case:raise ValueError("historical seeds contain duplicate historical_case_id")
        seed_by_case[item["historical_case_id"]]=item
    history_by_route={};seen_history=set()
    for index,draft in enumerate(scenarios):
        if not isinstance(draft,dict):raise ValueError(f"historical draft {index} must be an object")
        bid=draft.get("behavior_id")
        if not isinstance(bid,str) or bid in seen_history:raise ValueError("historical drafts contain missing or duplicate behavior_id")
        seen_history.add(bid);template=draft.get("request_template")
        if not isinstance(template,dict):raise ValueError(f"{bid} request_template is invalid")
        method,path=template.get("method"),template.get("path")
        seed=seed_by_case.get(draft.get("historical_case_id"))
        if seed is None:raise ValueError(f"{bid} has no matching historical seed")
        if seed.get("seed_id")!=bid:raise ValueError(f"{bid} historical seed ID does not match its draft")
        if (seed.get("method"),seed.get("path"))!=(method,path):raise ValueError(f"{bid} historical seed route does not match its draft")
        history_by_route.setdefault((method,path),[]).append({
            "behavior_id":bid,"historical_case_id":draft.get("historical_case_id"),"route_review":draft.get("route_review"),
            "request_shape":{"method":method,"path":path,
                "path_parameter_names":sorted(template.get("path_params",{}).keys()) if isinstance(template.get("path_params"),dict) else [],
                "query_parameter_names":sorted(template.get("query",{}).keys()) if isinstance(template.get("query"),dict) else [],
                "body_present_in_history":template.get("body_present_in_history") is True},
            "promotion_state":"PENDING_REVIEW"})
    packet_routes=[]
    for key,route in routes.items():
        trace,oracle=traces.get(key),oracle_items.get(key)
        if trace is None or oracle is None:raise ValueError(f"route {key[0]} {key[1]} is missing service trace or Oracle review item")
        behavior_id=behavior_routes[key].get("behavior_id")
        source=source_by_behavior.get(behavior_id)
        if route.get("source_match_status")=="EXACT_SOURCE_MATCH":source_state="EXACT_SOURCE_MATCH_REQUIRES_SEMANTIC_REVIEW"
        elif source is None:raise ValueError(f"non-exact route {key[0]} {key[1]} has no source review item")
        else:source_state=source_report_items[behavior_id]["review_status"]
        packet_routes.append({
            "behavior_id":behavior_id,"method":key[0],"path":key[1],"contract_kind":route.get("contract_kind"),
            "java_source_match_status":route.get("source_match_status"),
            "java_source_review_id":source.get("review_id") if source else None,"java_source_review_state":source_state,
            "java_source_review_decision":source_report_items[behavior_id].get("review_status") if source else None,
            "java_source_candidates":source.get("candidate_java_sources",[]) if source else route.get("java_sources",[]),
            "service_trace":trace,"oracle_review_id":oracle.get("review_id"),"oracle_queue_state":oracle.get("review_status","PENDING"),"oracle_decision_state":"NOT_EVALUATED",
            "oracle_approval_blockers":oracle.get("approval_blockers",[]),"required_review":oracle.get("required_review",[]),
            "historical_cases":history_by_route.get(key,[])})
    orphan_history=[]
    for key,items in history_by_route.items():
        if key not in routes:
            for item in items:
                orphan_history.append({
                    **item,
                    "unmatched_method":key[0],
                    "unmatched_path":key[1],
                    "mapping_state":"UNMAPPED_OR_METHOD_MISMATCH",
                    "promotion_state":"BLOCKED_PENDING_ROUTE_REVIEW"
                })
    orphan_history.sort(key=lambda item:item["behavior_id"])
    digests={"route_inventory_sha256":canonical_sha256(route_inventory),"behavior_catalog_sha256":canonical_sha256(behavior_catalog),"service_trace_sha256":canonical_sha256(service_trace),
        "java_source_review_queue_sha256":canonical_sha256(source_queue),"java_source_review_report_sha256":canonical_sha256(source_report),
        "oracle_review_queue_sha256":canonical_sha256(oracle_queue),
        "historical_drafts_sha256":canonical_sha256(historical_drafts),"historical_seeds_sha256":canonical_sha256(historical_seeds)}
    packet={"schema_version":"1.0.0","packet_id":"car-monit-api.behavior-review-packet","source_repository":repository,
        "source_revision":revision,"input_digests":digests,"summary":{
            "golden_routes":len(packet_routes),"java_source_exact_matches":sum(x["java_source_match_status"]=="EXACT_SOURCE_MATCH" for x in packet_routes),
            "java_source_reviews_pending":sum(x["java_source_review_state"]=="PENDING" for x in packet_routes),
            "oracle_queue_items_pending":sum(x["oracle_queue_state"]=="PENDING" for x in packet_routes),
            "historical_cases":len(scenarios),"historical_routes_represented":sum(1 for key in history_by_route if key in routes),
            "historical_cases_without_golden_route":len(orphan_history)},
        "routes":packet_routes,"unmapped_historical_cases":orphan_history,"policy":[
            "本工作包是人工审查导航索引，不是行为 Oracle，也不是审批记录。",
            "源码精确匹配只证明路由映射，不证明响应、异常、权限、事务或副作用行为。",
            "历史请求和响应的业务值不会从历史记录恢复；仅保留方法、路由模板和参数名称等结构信息。",
            "任何审批必须回写对应的独立证据台账，并由发布门禁重新校验摘要。"]}
    markdown=render_markdown(packet);packet["packet_sha256"]=canonical_sha256(packet)
    markdown+="\n\n工作包 SHA-256："+packet["packet_sha256"]+"\n"
    return packet,markdown

def render_markdown(packet:dict[str,Any])->str:
    s=packet["summary"];lines=["# 行为基准人工审查工作包","",f"- Java 仓库：{packet['source_repository']}",
        f"- 固定源码提交：{packet['source_revision']}",f"- Golden Routes：{s['golden_routes']}",
        f"- 来源裁决待审：{s['java_source_reviews_pending']}",f"- Oracle 队列待处理：{s['oracle_queue_items_pending']}",
        f"- 历史用例：{s['historical_cases']}",
        f"- 无法严格映射的历史用例：{s['historical_cases_without_golden_route']}","","## 审查顺序","",
        "1. 先完成非精确 Java 路由来源裁决；无法确认时保持 PENDING，确认不存在时明确记录实现缺口。",
        "2. 对每条 Golden Route 审查权限、Service/Mapper/外部依赖、事务、异常和副作用边界。",
        "3. 使用隔离环境和合成 Fixture 采集行为证据，再签署 Oracle 审批。",
        "4. 历史用例只能在父级路由来源和 Oracle 前置条件满足后，以合成请求/断言重新定义并独立审批。","",
        "## 路由审查清单","","| Behavior ID | Method / Path | Java source | Source review | Oracle queue | Historical cases |",
        "|---|---|---|---|---|---:|"]
    for x in packet["routes"]:
        lines.append(f"| {x['behavior_id']} | {x['method']} {x['path']} | {x['java_source_match_status']} | {x['java_source_review_state']} | {x['oracle_queue_state']} | {len(x['historical_cases'])} |")
    if packet["unmapped_historical_cases"]:
        lines.extend(["","## 无法严格映射的历史用例","",
            "| Historical ID | Method / Path | Route review | Mapping state |",
            "|---|---|---|---|"])
        for item in packet["unmapped_historical_cases"]:
            lines.append(f"| {item['behavior_id']} | {item['unmatched_method']} {item['unmatched_path']} | {item['route_review']} | {item['mapping_state']} |")
    lines.extend(["","## 证据摘要","",json.dumps(packet["input_digests"],ensure_ascii=False,indent=2,sort_keys=True),
        "","## 禁止事项","",
        "- 不得根据静态调用图猜测 HTTP 状态码、响应字段、排序、分页或异常语义。",
        "- 不得将 EXACT_SOURCE_MATCH 当作 Oracle 已批准。",
        "- 不得把历史请求/响应值、生产数据或真实凭据写入工作包。",
        "- 不得直接修改活动批准目录；审批应通过独立 ledger 和 CI 候选目录完成。",""])
    return "\n".join(lines)

def main()->int:
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ("route-inventory","behavior-catalog","service-trace","source-review-queue","source-review-report","oracle-review-queue","historical-drafts","historical-seeds","json-output","markdown-output"):
        parser.add_argument("--"+name,required=True)
    a=parser.parse_args()
    try:
        packet,md=build_review_packet(load_json(a.route_inventory),load_json(a.behavior_catalog),load_json(a.service_trace),load_json(a.source_review_queue),
            load_json(a.source_review_report),load_json(a.oracle_review_queue),load_json(a.historical_drafts),load_json(a.historical_seeds))
        for filename,value in ((a.json_output,json.dumps(packet,ensure_ascii=False,indent=2)+"\n"),(a.markdown_output,md)):
            path=Path(filename);path.parent.mkdir(parents=True,exist_ok=True);path.write_text(value,encoding="utf-8")
        print("BEHAVIOR_REVIEW_PACKET_OK "+" ".join(f"{k}={v}" for k,v in packet["summary"].items()));return 0
    except (OSError,UnicodeError,json.JSONDecodeError,ValueError) as exc:
        print(f"ERROR: {exc}",file=sys.stderr);return 2

if __name__=="__main__":raise SystemExit(main())
