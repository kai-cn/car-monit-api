#!/usr/bin/env python3
"""从固定版本的 Java Controller 注解生成路由源码追溯清单；不推断业务 Oracle。"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

CONTROLLER_ROOT = Path("ruoyi-admin/src/main/java/com/ruoyi/web/controller")
CLASS_RE = re.compile(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)")
PACKAGE_RE = re.compile(r"(?m)^\s*package\s+([A-Za-z0-9_.]+)\s*;")
MAPPING_RE = re.compile(r"@(GetMapping|PostMapping|PutMapping|DeleteMapping|PatchMapping|RequestMapping)\s*(?:\((.*?)\))?", re.S)
METHOD_RE = re.compile(r"\b(?:public|protected)\s+(?:static\s+)?[\w.$<>, ?\[\]]+\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(")
STRING_RE = re.compile(r'"([^"\\]*(?:\\.[^"\\]*)*)"')
INJECTED_FIELD_RE = re.compile(
    r"(?:(?:@Autowired|@Resource|@Inject)(?:\\([^)]*\\))?\\s*)+"
    r"(?:private|protected|public)\\s+([A-Za-z0-9_.$<>?, ]+)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*;"
)



def strip_comments(source: str) -> str:
    """移除 Java 注释，避免把注释示例误判为 Spring 路由。"""
    source = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), source, flags=re.S)
    return re.sub(r"(?m)//[^\n]*", "", source)


def mapping_paths(arguments: str | None) -> list[str]:
    """仅提取 RequestMapping 的 value/path，不把 produces/consumes 当成路由。"""
    if not arguments:
        return [""]
    named = re.search(r"\b(?:value|path)\s*=\s*(\{[^}]*\}|\"[^\"]*\")", arguments, re.S)
    if named:
        return [item.replace("\\/", "/") for item in STRING_RE.findall(named.group(1))]
    first = re.match(r"\s*\"([^\"]*)\"", arguments)
    return [first.group(1)] if first else [""]


def mapping_methods(annotation: str, arguments: str | None) -> list[str]:
    fixed = {
        "GetMapping": ["GET"], "PostMapping": ["POST"], "PutMapping": ["PUT"],
        "DeleteMapping": ["DELETE"], "PatchMapping": ["PATCH"]
    }
    if annotation in fixed:
        return fixed[annotation]
    if not arguments:
        return ["ANY"]
    method = re.search(r"\bmethod\s*=\s*(\{[^}]*\}|RequestMethod\.[A-Z]+)", arguments)
    if not method:
        return ["ANY"]
    return re.findall(r"RequestMethod\.([A-Z]+)", method.group(1)) or ["ANY"]


def normalize_path(value: str) -> str:
    """规范化 Spring 路径拼接，不改写路径参数名称。"""
    parts = [item for item in value.split("/") if item]
    return "/" + "/".join(parts)


def combine_paths(class_path: str, method_path: str) -> str:
    return normalize_path((class_path or "") + "/" + (method_path or ""))


def route_shape(path: str) -> str:
    return re.sub(r"\{[^/{}]+\}", "{}", path)


def extract_method_body(source: str, opening_brace: int) -> str:
    """按括号深度提取方法体，并跳过字符串中的花括号。"""
    depth = 0
    in_string = False
    in_char = False
    escaped = False
    for index in range(opening_brace, len(source)):
        char = source[index]
        if escaped:
            escaped = False
            continue
        if (in_string or in_char) and char == "\\\\":
            escaped = True
            continue
        if not in_char and char == '"' and not in_string:
            in_string = True
            continue
        if not in_char and char == '"' and in_string:
            in_string = False
            continue
        if not in_string and char == "'" and not in_char:
            in_char = True
            continue
        if not in_string and char == "'" and in_char:
            in_char = False
            continue
        if in_string or in_char:
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return source[opening_brace + 1:index]
    return ""


def dependency_calls(body: str, injected_fields: dict[str, str]) -> list[dict[str, str]]:
    """提取 Controller 方法体中对注入依赖的直接调用，不推断传递调用。"""
    calls: list[dict[str, str]] = []
    for field_name, field_type in sorted(injected_fields.items()):
        for match in re.finditer(r"\\b" + re.escape(field_name) + r"\\s*\\.\\s*([A-Za-z_][A-Za-z0-9_]*)\\s*\\(", body):
            calls.append({
                "field_name": field_name,
                "field_type": field_type.strip(),
                "method_name": match.group(1)
            })
    return calls


def parse_controller(path: Path, backend_root: Path) -> list[dict[str, Any]]:
    try:
        raw = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return []
    source = strip_comments(raw)
    class_match = CLASS_RE.search(source)
    if not class_match:
        return []
    prefix = source[:class_match.start()]
    class_mapping = list(MAPPING_RE.finditer(prefix))
    class_path = ""
    if class_mapping:
        candidate = class_mapping[-1]
        if candidate.group(1) == "RequestMapping":
            paths = mapping_paths(candidate.group(2))
            class_path = paths[0] if paths else ""
    class_name = class_match.group(1)
    package_match = PACKAGE_RE.search(source)
    package = package_match.group(1) if package_match else ""
    relative = path.relative_to(backend_root).as_posix()
    injected_fields = {
        match.group(2): match.group(1).strip()
        for match in INJECTED_FIELD_RE.finditer(source)
    }
    routes: list[dict[str, Any]] = []
    body = source[class_match.end():]
    for match in MAPPING_RE.finditer(body):
        annotation = match.group(1)
        arguments = match.group(2)
        tail = body[match.end():]
        method_match = METHOD_RE.search(tail)
        if not method_match:
            continue
        method_name = method_match.group(1)
        previous_method_end = body.rfind("}", 0, match.start()) + 1
        annotation_context = body[previous_method_end:match.end() + method_match.start()]
        protected = "@PreAuthorize" in annotation_context
        transactional = "@Transactional" in annotation_context or "@Transactional" in prefix
        method_absolute_end = class_match.end() + match.end() + method_match.end()
        opening_brace = source.find("{", method_absolute_end)
        method_body = extract_method_body(source, opening_brace) if opening_brace >= 0 else ""
        line_number = source[:class_match.end() + match.end() + method_match.start()].count("\\n") + 1
        calls = dependency_calls(method_body, injected_fields)
        for method in mapping_methods(annotation, arguments):
            for method_path in mapping_paths(arguments):
                routes.append({
                    "method": method,
                    "path": combine_paths(class_path, method_path),
                    "source_file": relative,
                    "package": package,
                    "controller": class_name,
                    "method_name": method_name,
                    "source_line": line_number,
                    "injected_dependencies": [
                        {"field_name": name, "field_type": field_type}
                        for name, field_type in sorted(injected_fields.items())
                    ],
                    "direct_dependency_calls": calls,
                    "mapping_annotation": annotation,
                    "preauthorize_annotation_present": protected,
                    "transactional_annotation_present": transactional
                })
    return routes


def build_inventory(contract: dict[str, Any], backend_root: Path, source_revision: str) -> dict[str, Any]:
    endpoints = contract.get("endpoints") if isinstance(contract, dict) else None
    if not isinstance(endpoints, list) or not endpoints:
        raise ValueError("route contract must contain a non-empty endpoints array")
    controller_root = backend_root / CONTROLLER_ROOT
    if not controller_root.is_dir():
        raise ValueError(f"Java controller root not found: {CONTROLLER_ROOT.as_posix()}")
    java_routes: list[dict[str, Any]] = []
    for path in sorted(controller_root.rglob("*.java")):
        java_routes.extend(parse_controller(path, backend_root))
    if not java_routes:
        raise ValueError("no Spring route mappings were discovered in the pinned Java source")
    exact_count = shape_count = missing_count = ambiguous_count = 0
    results: list[dict[str, Any]] = []
    for endpoint in endpoints:
        method, path = endpoint.get("method"), endpoint.get("path")
        if not isinstance(method, str) or not isinstance(path, str):
            raise ValueError("contract endpoint requires method and path strings")
        exact = [route for route in java_routes if route["method"] == method and route["path"] == path]
        shape = [route for route in java_routes if route["method"] == method and route_shape(route["path"]) == route_shape(path)]
        if len(exact) == 1:
            status, matches = "EXACT_SOURCE_MATCH", exact
            exact_count += 1
        elif len(exact) > 1:
            status, matches = "AMBIGUOUS_SOURCE_MATCH", exact
            ambiguous_count += 1
        elif len(shape) == 1:
            status, matches = "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER", shape
            shape_count += 1
        elif len(shape) > 1:
            status, matches = "AMBIGUOUS_TEMPLATE_MATCH", shape
            ambiguous_count += 1
        else:
            status, matches = "JAVA_SOURCE_NOT_FOUND", []
            missing_count += 1
        results.append({
            "method": method, "path": path, "contract_kind": endpoint.get("kind"),
            "source_match_status": status, "java_sources": matches
        })
    missing_examples = [
        {"method": item["method"], "path": item["path"]}
        for item in results if item["source_match_status"] == "JAVA_SOURCE_NOT_FOUND"
    ][:20]
    return {
        "schema_version": "1.0.0",
        "inventory_id": "car-monit-api.java-route-source-traceability",
        "source_repository": "kai-cn/car-monit-backend",
        "source_revision": source_revision,
        "source_root": CONTROLLER_ROOT.as_posix(),
        "contract_source": "car-monit-api-cpp/contracts/endpoints.golden.json",
        "summary": {
            "contract_routes": len(endpoints), "java_routes_discovered": len(java_routes),
            "exact_source_matches": exact_count, "template_shape_matches": shape_count,
            "ambiguous_matches": ambiguous_count, "java_source_not_found": missing_count
        },
        "routes": results,
        "java_source_not_found_examples": missing_examples,
        "java_routes": sorted(java_routes, key=lambda item: (item["method"], item["path"], item["source_file"], item["method_name"])),
        "limitations": [
            "静态注解扫描仅建立 Controller 路由来源追溯，不代表运行时路由一定启用。",
            "不解析 SecurityFilterChain、动态注册路由、网关重写、Servlet context path 或运行期代理。",
            "PreAuthorize/Transactional 字段仅表示源码注解存在，不证明调用路径实际经过授权/事务代理。",
            "源码映射不构成响应 Oracle；必须结合 Service、Mapper、配置、测试和隔离环境证据裁决。"
        ]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend-root", required=True)
    parser.add_argument("--contract", required=True)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        contract = json.loads(Path(args.contract).read_text(encoding="utf-8"))
        inventory = build_inventory(contract, Path(args.backend_root).resolve(), args.source_revision)
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(inventory, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        summary = inventory["summary"]
        print("JAVA_ROUTE_SOURCE_INVENTORY_OK " + " ".join(f"{key}={value}" for key, value in summary.items()))
        missing = inventory["java_source_not_found_examples"]
        if missing:
            print("JAVA_ROUTE_SOURCE_NOT_FOUND_SAMPLE " + json.dumps(missing, ensure_ascii=False))
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
