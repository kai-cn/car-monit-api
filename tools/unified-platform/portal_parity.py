#!/usr/bin/env python3
"""Portal 端点与错误码的契约对拍。

为什么需要它：`appendix/F-portal-metrics-openapi.yaml` 是**唯一契约**，但它是文档，
Java 侧是代码。文档加了端点代码没加，前端联调才发现；代码加了端点文档没加，
等于凭空造了一个没人认的接口。两边都是"人记得同步"的事，所以必须机器查。

查三件事：
1. 路径集合：OpenAPI 的 `paths` 与 `PortalEndpoint` 枚举逐条对应（含方法）；
2. 错误码：OpenAPI `ErrorBody.code` 的枚举值必须全部在 Java 侧有对应常量，
   反向也查——Java 造了个契约里没有的码，前端一样解析不了；
3. 端点类型：每个枚举项都要声明 `Kind`（校验规则），漏声明就是"这个端点没校验"。

退出码：0 一致，1 有差异，2 读不到输入（文件缺失/解析失败）。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OPENAPI = ROOT / "docs/unified-platform/appendix/F-portal-metrics-openapi.yaml"
ENDPOINT_ENUM = (
    ROOT
    / "pro-business-api/src/main/java/com/ruoyi/base/portal/PortalEndpoint.java"
)
AUTH_CODES = ROOT / "pro-business-api/src/main/java/com/ruoyi/base/auth/AuthErrorCode.java"
PORTAL_CODES = ROOT / "pro-business-api/src/main/java/com/ruoyi/base/portal/PortalErrorCode.java"


def openapi_endpoints(path: Path = OPENAPI) -> dict[str, set[str]]:
    """{path: {method, ...}}，方法小写。"""
    try:
        import yaml  # type: ignore
    except ImportError:  # pragma: no cover - 环境缺 pyyaml 时退化为正则
        text = path.read_text(encoding="utf-8")
        out: dict[str, set[str]] = {}
        current = None
        for line in text.splitlines():
            m = re.match(r"^  (/\S+):\s*$", line)
            if m:
                current = m.group(1)
                out[current] = set()
                continue
            m = re.match(r"^    (get|post|put|delete|patch):\s*$", line)
            if m and current:
                out[current].add(m.group(1))
        return out

    spec = yaml.safe_load(path.read_text(encoding="utf-8"))
    out = {}
    for p, item in (spec.get("paths") or {}).items():
        methods = {m for m in item if m in {"get", "post", "put", "delete", "patch"}}
        out[p] = methods
    return out


def java_endpoints(path: Path = ENDPOINT_ENUM) -> dict[str, set[str]]:
    """从枚举里抽 (path, kind)；本服务所有 Portal 端点都是 POST。"""
    text = path.read_text(encoding="utf-8")
    out: dict[str, set[str]] = {}
    # HIGHWAY_OVERVIEW("/api/v1/portal/...", "highway.overview", PortalQueryValidator.Kind.METRICS),
    for m in re.finditer(
        r'\("(/api/v1/portal/[^"]+)",\s*"([^"]+)",\s*PortalQueryValidator\.Kind\.([A-Z_]+)\)',
        text,
    ):
        out[m.group(1)] = {"post"}
    return out


def java_error_codes(*paths: Path) -> set[str]:
    codes: set[str] = set()
    for path in paths:
        text = path.read_text(encoding="utf-8")
        #     UNAUTHENTICATED(HttpStatus.UNAUTHORIZED, false),
        codes.update(re.findall(r"^\s{4}([A-Z][A-Z0-9_]*)\(HttpStatus\.", text, re.M))
    return codes


def openapi_error_codes(path: Path = OPENAPI) -> set[str]:
    text = path.read_text(encoding="utf-8")
    block = re.search(r"code:\s*\n\s*type:\s*string\s*\n\s*enum:\s*\[([^\]]+)\]", text)
    if not block:
        raise SystemExit("解析失败：找不到 ErrorBody.code 的 enum")
    return {c.strip() for c in block.group(1).split(",") if c.strip()}


def endpoint_kinds(path: Path = ENDPOINT_ENUM) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    return {
        m.group(1): m.group(2)
        for m in re.finditer(r'\("(/api/v1/portal/[^"]+)",\s*"[^"]+",\s*PortalQueryValidator\.Kind\.([A-Z_]+)\)', text)
    }


def diff(openapi_path: Path = OPENAPI,
         enum_path: Path = ENDPOINT_ENUM,
         auth_codes: Path = AUTH_CODES,
         portal_codes: Path = PORTAL_CODES) -> list[str]:
    problems: list[str] = []

    spec = openapi_endpoints(openapi_path)
    code = java_endpoints(enum_path)

    for path, methods in sorted(spec.items()):
        if path not in code:
            problems.append(f"OpenAPI 有、实现没有：{path} {sorted(methods)}")
        elif methods != code[path]:
            problems.append(f"方法不一致：{path} 契约={sorted(methods)} 实现={sorted(code[path])}")
    for path in sorted(code):
        if path not in spec:
            problems.append(f"实现有、OpenAPI 没有：{path}（凭空多出的接口没人认）")

    spec_codes = openapi_error_codes(openapi_path)
    code_codes = java_error_codes(auth_codes, portal_codes)
    for missing in sorted(spec_codes - code_codes):
        problems.append(f"契约错误码没有 Java 实现：{missing}")
    for extra in sorted(code_codes - spec_codes):
        problems.append(f"Java 错误码不在契约里：{extra}（前端解析不了）")

    kinds = endpoint_kinds(enum_path)
    for path in sorted(code):
        if path not in kinds:
            problems.append(f"端点没有声明校验类型 Kind：{path}")

    return problems


def main(argv: list[str] | None = None) -> int:
    import argparse

    parser = argparse.ArgumentParser(description="Portal 端点与错误码契约对拍")
    parser.add_argument("--openapi", type=Path, default=OPENAPI, help="OpenAPI 契约路径")
    parser.add_argument("--enum", type=Path, default=ENDPOINT_ENUM, help="PortalEndpoint.java 路径")
    args = parser.parse_args(argv)

    for path in (args.openapi, args.enum, AUTH_CODES, PORTAL_CODES):
        if not path.exists():
            print(f"缺少输入文件：{path}", file=sys.stderr)
            return 2

    problems = diff(openapi_path=args.openapi, enum_path=args.enum)
    spec = openapi_endpoints(args.openapi)
    if problems:
        print(f"Portal 契约对拍失败，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1

    codes = openapi_error_codes()
    print(f"Portal 契约对拍通过：{len(spec)} 个端点、{len(codes)} 个错误码一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())
