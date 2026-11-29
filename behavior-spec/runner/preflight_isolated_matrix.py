#!/usr/bin/env python3
"""在隔离矩阵发出首个 HTTP 请求前校验环境、目标和执行授权。"""
from __future__ import annotations
import argparse,hashlib,importlib.util,ipaddress,json,os,re,sys
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

ROOT=Path(__file__).resolve().parents[2]
ENVIRONMENT_ID_RE=re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")

def load_json(path:str)->Any:
    try:return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError,UnicodeError,json.JSONDecodeError) as exc:raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None

def load_matrix_probe():
    spec=importlib.util.spec_from_file_location("matrix_probe",Path(__file__).with_name("matrix_probe.py"))
    if spec is None or spec.loader is None:raise RuntimeError("cannot load matrix_probe.py")
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module

def sha256_text(value:str)->str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()

def canonical_sha256(value:Any)->str:
    raw=json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()

def is_loopback_host(hostname:str|None)->bool:
    """通过 IP 地址语义识别 loopback，兼容 IPv6 压缩/展开写法。"""
    if not hostname:
        return False
    if hostname.lower()=="localhost":
        return True
    try:
        return ipaddress.ip_address(hostname).is_loopback
    except ValueError:
        return False

def canonicalize_base_url(value:str)->str:
    """将等价 Base URL 归一化，防止不同语言目标实际指向同一服务。"""
    parsed=urlsplit(value)
    scheme=parsed.scheme.lower()
    hostname=parsed.hostname
    if not hostname:
        raise ValueError("target base URL has no hostname")
    try:
        port=parsed.port
    except ValueError:
        raise ValueError("target base URL port is invalid") from None
    try:
        address=ipaddress.ip_address(hostname)
    except ValueError:
        host=hostname.rstrip(".").encode("idna").decode("ascii").lower()
    else:
        host=address.compressed.lower()
        if address.version==6:
            host=f"[{host}]"
    if (scheme=="https" and port==443) or (scheme=="http" and port==80):
        port=None
    netloc=host+(f":{port}" if port is not None else "")
    path=parsed.path.rstrip("/")
    return parsed._replace(scheme=scheme,netloc=netloc,path=path,query="",fragment="").geturl()

def build_preflight(catalog:dict[str,Any],target_config:dict[str,Any],environment:dict[str,str],
                    allow_remote:bool,allow_write:bool,allow_write_repeat:bool,
                    allow_response_preview:bool,source_revision:str,repository:str,ref:str,
                    workflow_run_id:int,workflow_run_attempt:int)->dict[str,Any]:
    """生成不含 URL、密钥或业务值的隔离环境预检报告。"""
    matrix=load_matrix_probe()
    errors=[]
    catalog_errors=matrix.behavior_compare.validate_catalog(catalog)
    errors.extend("catalog: "+item for item in catalog_errors)
    target_errors=matrix.validate_targets(target_config)
    errors.extend("target matrix: "+item for item in target_errors)
    targets=target_config.get("targets",[]) if isinstance(target_config,dict) else []
    enabled_targets=[item for item in targets if isinstance(item,dict) and item.get("enabled") is True]
    enabled_scenarios=[item for item in catalog.get("scenarios",[]) if isinstance(item,dict) and item.get("enabled") is True] if isinstance(catalog,dict) else []
    if not enabled_scenarios:errors.append("approved catalog has no enabled scenarios")
    if len(enabled_targets)<2:errors.append("at least two isolated targets must be enabled")
    if not re.fullmatch(r"[0-9a-f]{40}",source_revision):
        errors.append("source revision must be a full lowercase commit SHA")
    if repository!="kai-cn/car-monit-api" or ref!="refs/heads/master":
        errors.append("preflight must run in the protected master workflow context")
    if any(not isinstance(value,int) or isinstance(value,bool) or value<=0 for value in (workflow_run_id,workflow_run_attempt)):
        errors.append("workflow run ID and attempt must be positive integers")
    environment_id=environment.get("BEHAVIOR_SPEC_ENVIRONMENT_ID","")
    if not ENVIRONMENT_ID_RE.fullmatch(environment_id):errors.append("BEHAVIOR_SPEC_ENVIRONMENT_ID is missing or invalid")
    target_records=[]
    canonical_urls=[]
    prepared_collectors:dict[tuple[str,str],dict[str,Any]]={}
    for target in enabled_targets:
        variant=target.get("variant","<invalid>")
        env_name=target.get("base_url_env","")
        base_url=environment.get(env_name,"") if isinstance(env_name,str) else ""
        if not base_url:
            errors.append(f"{variant}: required base URL environment variable {env_name or '<invalid>'} is not set")
            continue
        try:
            matrix.validate_base_url(base_url,allow_remote and target.get("allow_remote") is True)
            parsed=urlsplit(base_url)
            is_loopback=is_loopback_host(parsed.hostname)
            if not is_loopback and parsed.scheme!="https":
                errors.append(f"{variant}: remote isolated targets must use HTTPS")
            normalized=canonicalize_base_url(base_url)
            canonical_urls.append(normalized)
            target_records.append({
                "variant":variant,"base_url_env":env_name,
                "base_url_sha256":sha256_text(normalized),
                "scheme":parsed.scheme,"remote":not is_loopback,
                "allow_write":target.get("allow_write") is True,
                "allow_write_repeat":target.get("allow_write_repeat") is True,
                "allow_response_preview":target.get("allow_response_preview") is True
            })
        except ValueError as exc:
            errors.append(f"{variant}: {exc}")
    if len(canonical_urls)!=len(set(canonical_urls)):
        errors.append("enabled targets resolve to duplicate base URLs")
    has_side_effects=False
    for scenario in enabled_scenarios:
        behavior_id=scenario.get("behavior_id","<missing-id>")
        method=scenario.get("method")
        if method in matrix.WRITE_METHODS and not allow_write:
            errors.append(f"{behavior_id}: write scenario requires the workflow allow_write approval")
        if method in matrix.WRITE_METHODS and any(not target.get("allow_write",False) for target in enabled_targets):
            errors.append(f"{behavior_id}: every enabled target must explicitly allow writes")
        repeat=scenario.get("repeat",3 if method in {"GET","HEAD","OPTIONS"} else 1)
        if method in matrix.WRITE_METHODS and repeat>1:
            if not allow_write_repeat or scenario.get("repeat_safe") is not True:
                errors.append(f"{behavior_id}: repeated write requires workflow approval and repeat_safe=true")
            if any(not target.get("allow_write_repeat",False) for target in enabled_targets):
                errors.append(f"{behavior_id}: every enabled target must explicitly allow repeated writes")
        if scenario.get("capture_body_preview") is True:
            if not allow_response_preview:
                errors.append(f"{behavior_id}: response preview requires workflow approval")
            if any(not target.get("allow_response_preview",False) for target in enabled_targets):
                errors.append(f"{behavior_id}: every enabled target must explicitly allow response previews")
        rules=scenario.get("assertions",{}).get("side_effects",[]) if isinstance(scenario.get("assertions"),dict) else []
        if rules:
            has_side_effects=True
            for target in enabled_targets:
                try:
                    manifest=matrix.load_collector_manifest(target,scenario)
                    prepared_collectors[(target.get("variant","<invalid>"),behavior_id)]=manifest
                except (OSError,ValueError) as exc:
                    errors.append(f"{target.get('variant')}/{behavior_id}: collector manifest preflight failed: {exc}")
    collector_raw=environment.get("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON","")
    collector_env_valid=True
    if has_side_effects:
        collector_env_valid=False
        if not collector_raw:
            errors.append("side-effect scenarios require BEHAVIOR_SPEC_COLLECTOR_ENV_JSON")
        else:
            try:
                parsed_collector=json.loads(collector_raw)
                if not isinstance(parsed_collector,dict):
                    raise ValueError("collector environment must be an object")
                invalid_entries=[
                    name for name,value in parsed_collector.items()
                    if not isinstance(name,str) or not re.fullmatch(r"^[A-Z][A-Z0-9_]*$",name)
                    or not isinstance(value,str) or not value
                ]
                if invalid_entries:
                    raise ValueError("collector environment contains invalid names or empty values")
                required_names:set[str]=set()
                for manifest in prepared_collectors.values():
                    required_names.update(matrix.collect_side_effects.environment_references(manifest))
                unused=sorted(set(parsed_collector)-required_names)
                missing=sorted(
                    name for name in required_names
                    if not (isinstance(environment.get(name),str) and environment.get(name))
                    and name not in parsed_collector
                )
                if unused:
                    errors.append("collector environment contains unreferenced names: "+", ".join(unused))
                if missing:
                    errors.append("collector environment is missing required references: "+", ".join(missing))
                weak_digest_keys=[]
                for manifest in prepared_collectors.values():
                    key_name=manifest.get("digest_key_env")
                    environment_value=environment.get(key_name,"")
                    value=environment_value if environment_value else parsed_collector.get(key_name,"")
                    if isinstance(value,str) and value and len(value.encode("utf-8"))<32:
                        weak_digest_keys.append(key_name)
                if weak_digest_keys:
                    errors.append("collector digest key must contain at least 32 UTF-8 bytes: "+", ".join(sorted(set(weak_digest_keys))))
                collector_env_valid=not invalid_entries and not unused and not missing and not weak_digest_keys
            except (json.JSONDecodeError,ValueError):
                errors.append("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON must be a valid string-to-string JSON object with referenced names only")
    report={
        "schema_version":"1.0.0","report_id":"car-monit-api.isolated-environment-preflight",
        "status":"READY" if not errors else "NOT_READY",
        "source_revision":source_revision,
        "workflow":{"repository":repository,"ref":ref,"run_id":workflow_run_id,"run_attempt":workflow_run_attempt},
        "catalog_sha256":canonical_sha256(catalog),
        "target_matrix_sha256":canonical_sha256(target_config),
        "environment_id_sha256":sha256_text(environment_id) if environment_id else None,
        "summary":{"enabled_targets":len(enabled_targets),"enabled_scenarios":len(enabled_scenarios),
            "distinct_target_urls":len(set(canonical_urls)),"side_effect_scenarios":sum(
                1 for item in enabled_scenarios if isinstance(item.get("assertions"),dict) and item["assertions"].get("side_effects")),
            "collector_environment_valid":collector_env_valid,"blockers":len(errors)},
        "targets":target_records,"errors":errors,
        "policy":[
            "本报告只校验配置和授权，不会发送 HTTP 请求或连接任何业务服务。",
            "目标 URL 和 Collector 环境变量值不会写入报告，仅记录 URL SHA-256。",
            "写操作、重复写和响应预览必须同时获得工作流输入与目标矩阵双重授权。",
            "READY 不代表业务行为验证通过；真实运行仍需受保护 Environment 审批和独立证据验收。"
        ]
    }
    return report

def main()->int:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog",required=True);parser.add_argument("--targets",required=True)
    parser.add_argument("--output",required=True);parser.add_argument("--allow-remote",action="store_true")
    parser.add_argument("--allow-write",action="store_true");parser.add_argument("--allow-write-repeat",action="store_true")
    parser.add_argument("--allow-response-preview",action="store_true")
    parser.add_argument("--source-revision",required=True)
    parser.add_argument("--repository",required=True)
    parser.add_argument("--ref",required=True)
    parser.add_argument("--workflow-run-id",required=True,type=int)
    parser.add_argument("--workflow-run-attempt",required=True,type=int)
    args=parser.parse_args()
    try:
        report=build_preflight(load_json(args.catalog),load_json(args.targets),dict(os.environ),
            args.allow_remote,args.allow_write,args.allow_write_repeat,args.allow_response_preview,
            args.source_revision,args.repository,args.ref,args.workflow_run_id,args.workflow_run_attempt)
        output=Path(args.output);output.parent.mkdir(parents=True,exist_ok=True)
        output.write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
        print("ISOLATED_ENVIRONMENT_PREFLIGHT "+report["status"]+" "+" ".join(
            f"{key}={value}" for key,value in report["summary"].items()))
        if report["errors"]:
            for error in report["errors"]:print("BLOCKED: "+error,file=sys.stderr)
            return 2
        return 0
    except (OSError,UnicodeError,ValueError) as exc:
        print(f"ERROR: {exc}",file=sys.stderr);return 2

if __name__=="__main__":raise SystemExit(main())
