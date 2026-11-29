#!/usr/bin/env python3
"""从 Controller 路由追溯到 Service 实现、直接依赖调用及 Mapper XML 语句。"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
from pathlib import Path
from typing import Any

ROUTE_SCANNER_PATH = Path(__file__).with_name("import_java_route_sources.py")
SPEC = importlib.util.spec_from_file_location("import_java_route_sources", ROUTE_SCANNER_PATH)
route_scanner = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(route_scanner)

CLASS_RE = re.compile(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)")
INTERFACE_RE = re.compile(r"\binterface\s+([A-Za-z_][A-Za-z0-9_]*)")
PACKAGE_RE = re.compile(r"(?m)^\s*package\s+([A-Za-z0-9_.]+)\s*;")
IMPLEMENTS_RE = re.compile(r"\bimplements\s+([^\{]+)")
METHOD_PREFIX = r"\b(?:public|protected)\s+(?:static\s+)?[\w.$<>, ?\[\]]+\s+"


def simple_type(value: str) -> str:
    """去除泛型和包名前缀，取得 Java 类型简单名。"""
    raw = value.split("<", 1)[0].strip().split(".")[-1]
    return raw.replace("[]", "").strip()


def read_source(path: Path) -> str:
    try:
        return route_scanner.strip_comments(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError):
        return ""


def find_method(source: str, method_name: str) -> dict[str, Any] | None:
    """定位 Service 实现方法并提取方法体内的直接依赖调用。"""
    pattern = re.compile(METHOD_PREFIX + re.escape(method_name) + r"\\s*\\(")
    match = pattern.search(source)
    if not match:
        return None
    previous_end = source.rfind("}", 0, match.start()) + 1
    annotation_context = source[previous_end:match.start()]
    opening = source.find("{", match.end())
    body = route_scanner.extract_method_body(source, opening) if opening >= 0 else ""
    injected = {
        item.group(2): item.group(1).strip()
        for item in route_scanner.INJECTED_FIELD_RE.finditer(source)
    }
    return {
        "source_line": source[:match.start()].count("\\n") + 1,
        "transactional_annotation_present": "@Transactional" in annotation_context or "@Transactional" in source[:source.find("class ")],
        "direct_dependency_calls": route_scanner.dependency_calls(body, injected),
        "injected_dependencies": [
            {"field_name": name, "field_type": field_type}
            for name, field_type in sorted(injected.items())
        ]
    }


def classify_dependency(field_type: str) -> str:
    """按类型名称分类直接依赖，不把调用名解释成已发生的副作用。"""
    name = simple_type(field_type).lower()
    if name.endswith("mapper"):
        return "MAPPER"
    if "redis" in name:
        return "REDIS_CLIENT"
    if "kafka" in name:
        return "KAFKA_CLIENT"
    if any(token in name for token in ("client", "resttemplate", "webclient", "http")):
        return "EXTERNAL_CLIENT"
    return "OTHER_DEPENDENCY"


def build_xml_index(backend_root: Path) -> dict[str, list[tuple[Path, str]]]:
    """一次性建立 Mapper XML namespace 索引，避免逐调用重复扫描文件。"""
    index: dict[str, list[tuple[Path, str]]] = {}
    for xml_path in backend_root.rglob("*.xml"):
        try:
            xml = xml_path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        namespace_match = re.search(r"<mapper\b[^>]*\bnamespace\s*=\s*['\"]([^'\"]+)['\"]", xml)
        if namespace_match:
            index.setdefault(namespace_match.group(1), []).append((xml_path, xml))
    return index


def mapper_xml_evidence(mapper_path: Path | None, mapper_type: str,
                        method_name: str, backend_root: Path,
                        xml_index: dict[str, list[tuple[Path, str]]]) -> dict[str, Any]:
    if mapper_path is None:
        return {"status": "MAPPER_INTERFACE_NOT_FOUND", "xml_sources": []}
    source = read_source(mapper_path)
    package = PACKAGE_RE.search(source)
    namespace = f"{package.group(1)}.{mapper_type}" if package else mapper_type
    matches = []
    statement_pattern = re.compile(
        r"<(select|insert|update|delete)\b(?=[^>]*\bid\s*=\s*['\"]"
        + re.escape(method_name) + r"['\"])[^>]*>",
        re.I | re.S
    )
    for xml_path, xml in xml_index.get(namespace, []):
        for statement in statement_pattern.finditer(xml):
            matches.append({
                "statement_kind": statement.group(1).lower(),
                "source_file": xml_path.relative_to(backend_root).as_posix(),
                "namespace": namespace,
                "statement_id": method_name
            })
    return {
        "status": "XML_STATEMENT_FOUND" if matches else "NO_XML_STATEMENT_FOUND",
        "xml_sources": sorted(matches, key=lambda item: item["source_file"])
    }


def trace_service_call(backend_root: Path, all_java: list[Path],
                       dependency: dict[str, str], call: dict[str, str],
                       xml_index: dict[str, list[tuple[Path, str]]]) -> dict[str, Any]:
    service_type = simple_type(dependency["field_type"])
    interface_paths = [path for path in all_java if path.name == service_type + ".java"]
    implementations: list[dict[str, Any]] = []
    interface_refs = [path.relative_to(backend_root).as_posix() for path in interface_paths]
    for interface_path in interface_paths:
        interface_source = read_source(interface_path)
        interface_decl = INTERFACE_RE.search(interface_source)
        if not interface_decl:
            continue
        interface_methods = re.search(
            r"\b" + re.escape(call["method_name"]) + r"\s*\(",
            interface_source
        )
        if not interface_methods:
            continue
        for impl_path in all_java:
            impl_source = read_source(impl_path)
            class_match = CLASS_RE.search(impl_source)
            if not class_match or not IMPLEMENTS_RE.search(impl_source):
                continue
            implemented = IMPLEMENTS_RE.search(impl_source).group(1)
            implemented_types = [simple_type(item) for item in implemented.split(",")]
            if service_type not in implemented_types:
                continue
            method = find_method(impl_source, call["method_name"])
            if method is None:
                continue
            direct_calls = []
            for direct in method["direct_dependency_calls"]:
                field = next((item for item in method["injected_dependencies"]
                              if item["field_name"] == direct["field_name"]), None)
                if not field:
                    continue
                kind = classify_dependency(field["field_type"])
                evidence: dict[str, Any] = {
                    **direct, "dependency_kind": kind
                }
                if kind == "MAPPER":
                    mapper_type = simple_type(field["field_type"])
                    mapper_paths = [path for path in all_java if path.name == mapper_type + ".java"]
                    evidence["mapper_evidence"] = mapper_xml_evidence(
                        mapper_paths[0] if mapper_paths else None,
                        mapper_type, direct["method_name"], backend_root, xml_index
                    )
                direct_calls.append(evidence)
            implementations.append({
                "implementation_class": class_match.group(1),
                "source_file": impl_path.relative_to(backend_root).as_posix(),
                "source_line": method["source_line"],
                "transactional_annotation_present": method["transactional_annotation_present"],
                "direct_dependency_calls": direct_calls
            })
    if not interface_paths:
        status = "SERVICE_INTERFACE_NOT_FOUND"
    elif not implementations:
        status = "SERVICE_IMPLEMENTATION_NOT_FOUND"
    elif len(implementations) > 1:
        status = "MULTIPLE_SERVICE_IMPLEMENTATIONS"
    else:
        status = "SERVICE_IMPLEMENTATION_FOUND"
    return {
        "service_type": service_type,
        "service_method": call["method_name"],
        "interface_sources": interface_refs,
        "status": status,
        "implementations": sorted(implementations, key=lambda item: item["source_file"])
    }


def build_trace(inventory: dict[str, Any], backend_root: Path) -> dict[str, Any]:
    all_java = sorted(backend_root.rglob("*.java"))
    xml_index = build_xml_index(backend_root)
    service_cache: dict[tuple[str, str], dict[str, Any]] = {}
    if not all_java:
        raise ValueError("no Java sources found in backend checkout")
    routes = []
    counters = {
        "routes": len(inventory.get("routes", [])),
        "service_calls": 0, "service_implementations_found": 0,
        "mapper_xml_statement_matches": 0, "redis_client_calls": 0,
        "kafka_client_calls": 0, "external_client_calls": 0
    }
    for route in inventory.get("routes", []):
        route_sources = []
        for java_source in route.get("java_sources", []):
            source_path = backend_root / java_source["source_file"]
            dependencies = {item["field_name"]: item for item in java_source.get("injected_dependencies", [])}
            service_calls = []
            for call in java_source.get("direct_dependency_calls", []):
                dependency = dependencies.get(call["field_name"])
                if not dependency:
                    continue
                kind = classify_dependency(dependency["field_type"])
                if kind == "MAPPER":
                    evidence = {
                        **call, "dependency_kind": kind,
                        "mapper_evidence": mapper_xml_evidence(
                            next((path for path in all_java if path.name == simple_type(dependency["field_type"]) + ".java"), None),
                            simple_type(dependency["field_type"]), call["method_name"], backend_root, xml_index
                        )
                    }
                    if evidence["mapper_evidence"]["status"] == "XML_STATEMENT_FOUND":
                        counters["mapper_xml_statement_matches"] += len(evidence["mapper_evidence"]["xml_sources"])
                    service_calls.append(evidence)
                elif kind == "REDIS_CLIENT":
                    counters["redis_client_calls"] += 1
                    service_calls.append({**call, "dependency_kind": kind})
                elif kind == "KAFKA_CLIENT":
                    counters["kafka_client_calls"] += 1
                    service_calls.append({**call, "dependency_kind": kind})
                elif kind == "EXTERNAL_CLIENT":
                    counters["external_client_calls"] += 1
                    service_calls.append({**call, "dependency_kind": kind})
                else:
                    service_calls.append({**call, "dependency_kind": kind})
            traced = []
            for call in java_source.get("direct_dependency_calls", []):
                dependency = dependencies.get(call["field_name"])
                if not dependency:
                    continue
                service_type = simple_type(dependency["field_type"])
                if service_type.endswith("Service"):
                    cache_key = (simple_type(dependency["field_type"]), call["method_name"])
                    if cache_key not in service_cache:
                        service_cache[cache_key] = trace_service_call(
                            backend_root, all_java, dependency, call, xml_index
                        )
                    traced.append(service_cache[cache_key])
                    counters["service_calls"] += 1
                    if traced[-1]["status"] == "SERVICE_IMPLEMENTATION_FOUND":
                        counters["service_implementations_found"] += 1
                    for impl in traced[-1]["implementations"]:
                        for dep_call in impl["direct_dependency_calls"]:
                            kind = dep_call["dependency_kind"]
                            if kind == "MAPPER" and dep_call.get("mapper_evidence", {}).get("status") == "XML_STATEMENT_FOUND":
                                counters["mapper_xml_statement_matches"] += len(dep_call["mapper_evidence"]["xml_sources"])
                            elif kind == "REDIS_CLIENT":
                                counters["redis_client_calls"] += 1
                            elif kind == "KAFKA_CLIENT":
                                counters["kafka_client_calls"] += 1
                            elif kind == "EXTERNAL_CLIENT":
                                counters["external_client_calls"] += 1
            route_sources.append({
                "controller": java_source["controller"],
                "method_name": java_source["method_name"],
                "source_file": java_source["source_file"],
                "source_line": java_source.get("source_line"),
                "controller_direct_dependency_calls": service_calls,
                "service_call_traces": traced
            })
        routes.append({
            "method": route["method"], "path": route["path"],
            "source_match_status": route["source_match_status"],
            "java_sources": route_sources
        })
    return {
        "schema_version": "1.0.0",
        "inventory_id": "car-monit-api.java-service-mapper-traceability",
        "source_repository": inventory.get("source_repository"),
        "source_revision": inventory.get("source_revision"),
        "summary": counters,
        "routes": routes,
        "limitations": [
            "仅追踪 Controller -> 直接注入 Service -> Service 实现中的直接依赖调用。",
            "不构建完整跨方法/跨模块调用图，不解析 MyBatis 动态 SQL 的最终运行结果。",
            "Mapper XML 标签仅记录 select/insert/update/delete 声明，不证明语句在本次请求中实际执行。",
            "Redis/Kafka/HTTP 类型分类来自字段类型名称，不代表调用一定产生副作用。",
            "源码追溯不构成行为 Oracle；必须由隔离环境采集响应和副作用证据。"
        ]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend-root", required=True)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        inventory = json.loads(Path(args.route_inventory).read_text(encoding="utf-8"))
        result = build_trace(inventory, Path(args.backend_root).resolve())
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print("JAVA_SERVICE_MAPPER_TRACE_OK " + " ".join(f"{key}={value}" for key, value in result["summary"].items()))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
