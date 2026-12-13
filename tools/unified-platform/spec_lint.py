#!/usr/bin/env python3
"""统一平台 Spec 一致性门禁。

把散落在 10 份文档 + 8 份附录里的手工校验固化为可执行检查，供 CI 与本地
pre-commit 使用。任一检查失败即以非零码退出。

检查项
------
C01 本地链接完整性（相对路径 + 锚点文件存在）
C02 文档版本头一致性（版本号、日期统一）
C03 ADR 编号：索引表与详情标题一一对应且连续
C04 OPEN 编号：连续且全部在索引表登记
C05 接口矩阵：452 行、16 列全量非空、处置码/风险级枚举、迁移项必备字段
C06 附录交叉引用：字段映射的来源类型、指标端点、Provider 均可在注册表/契约中追溯
C07 README 声称的规模数字与实际产物行数一致
C08 Mermaid 块结构配对（flowchart 的 subgraph/end、sequence 的 alt|par|loop/end）
C09 机读附录可解析（JSON / YAML / CSV 编码）
C10 核心 DDL 与文档声称的表清单一致
C11 指标阈值：机读「阈值规则」齐全、可解析，且与人类「阈值」语义一致
C12 迁移集与附录 E 的表集合一致（防止只部署了一半的表）

用法
----
    python3 tools/unified-platform/spec_lint.py            # 人类可读
    python3 tools/unified-platform/spec_lint.py --json     # CI 消费
    python3 tools/unified-platform/spec_lint.py -q         # 仅输出失败项
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sys
import unicodedata
import urllib.parse
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

sys.path.insert(0, str(Path(__file__).resolve().parent))

from metric_diff import parse_rule, parse_tolerance  # noqa: E402

# --------------------------------------------------------------------------
# 常量：与文档约定绑定的期望值。改动需同步 README 与 08 决策记录。
# --------------------------------------------------------------------------

EXPECTED_VERSION = "v1.0"       # spec 谱系（冻结）
EXPECTED_DATE = "2026-12-11"
BASELINE_VERSION = "v1.4"       # v1.4 目标库校准基线（README）
BASELINE_DATE = "2026-12-12"

EXPECTED_ENDPOINTS = 452
EXPECTED_FIELD_MAPPINGS = 52
EXPECTED_METRICS = 35
EXPECTED_ADRS = 22
EXPECTED_OPENS = 20
EXPECTED_SOURCES = 12
EXPECTED_PROVIDERS = 16
EXPECTED_RETENTION_CLASSES = 22
EXPECTED_DDL_TABLES = 11

DISPOSITIONS = ("MIGRATE", "ADAPT", "KEEP", "OUT_OF_SCOPE")
RISK_CLASSES = ("DATA_METRIC", "DATA_DETAIL", "CONFIG", "AUTH", "HEALTH")

SPEC_DIR = Path("docs/unified-platform")
# 2026-12-11 谱系清理：顶层 01–10（spec 谱系，2026-12-10）已整体迁入 spec-legacy/，
# 与 v1.0/（唯一架构基线）在目录上彻底分开，避免新人先读到旧口径。
# 迁移只改位置、不改内容；本文件的检查强度不变，负向用例仍会红。
SPEC_LEGACY_DIR = SPEC_DIR / "spec-legacy"
APPENDIX_DIR = SPEC_DIR / "appendix"

# 03 §6：Portal 侧文档省略该公共前缀，契约文件带全前缀
API_PREFIX = "/api/v1"

# 正文文档：README + 01..10
DOC_GLOB = "[0-9][0-9]-*.md"

SEQUENCE_BLOCK_OPENERS = ("alt", "par", "loop", "opt", "critical", "break", "rect")


# --------------------------------------------------------------------------
# 结果模型
# --------------------------------------------------------------------------


@dataclass
class Finding:
    """单条检查结果。level 为 error 时整体失败。"""

    check: str
    level: str  # error | warn
    message: str
    location: str = ""

    def render(self) -> str:
        loc = f" [{self.location}]" if self.location else ""
        return f"{self.level.upper():5s} {self.check}{loc}  {self.message}"


@dataclass
class Report:
    findings: list[Finding] = field(default_factory=list)
    stats: dict[str, Any] = field(default_factory=dict)

    def error(self, check: str, msg: str, loc: str = "") -> None:
        self.findings.append(Finding(check, "error", msg, loc))

    def warn(self, check: str, msg: str, loc: str = "") -> None:
        self.findings.append(Finding(check, "warn", msg, loc))

    @property
    def errors(self) -> list[Finding]:
        return [f for f in self.findings if f.level == "error"]

    @property
    def warnings(self) -> list[Finding]:
        return [f for f in self.findings if f.level == "warn"]

    @property
    def ok(self) -> bool:
        return not self.errors


# --------------------------------------------------------------------------
# 通用工具
# --------------------------------------------------------------------------


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def strip_fenced_code(md: str) -> str:
    """移除 ``` 围栏块，避免把示例里的链接/关键字当成真实结构。"""
    return re.sub(r"^```.*?^```", "", md, flags=re.S | re.M)


def baseline_files() -> list[Path]:
    """v1.0/ 基线文档（00–14）。这是唯一架构基线，必须参与链接与图结构校验。"""
    return sorted(SPEC_DIR.glob("v1.0/[0-9][0-9]-*.md"))


def md_files() -> list[Path]:
    """C01/C08 覆盖范围：spec 谱系正文 + 基线文档 + 基线入口 README。

    2026-12-11 起把 `v1.0/` 纳入：此前只校验已冻结的 spec 谱系，
    真正要照着做的基线文档反而没人查链接（首轮即查出 1 条真断链）。
    """
    files = sorted(SPEC_LEGACY_DIR.glob(DOC_GLOB))
    files += baseline_files()
    readme = SPEC_DIR / "README.md"
    if readme.exists():
        files.append(readme)
    return files


def header_files() -> list[Path]:
    """C02 覆盖范围：spec 谱系（版本头冻结）+ 基线入口 README。

    `v1.0/` 各篇按自身最后修订版本标注（v1.2/v1.3/v1.4 并存），
    集合版本由 README 断言；强制统一会抹掉每篇的真实修订史。
    """
    files = sorted(SPEC_LEGACY_DIR.glob(DOC_GLOB))
    readme = SPEC_DIR / "README.md"
    if readme.exists():
        files.append(readme)
    return files


def link_files() -> list[Path]:
    """C01 覆盖范围：正文 + 谱系索引页。

    spec-legacy/README.md 是迁移说明页，不参与版本头（C02）校验，
    但它指向的路径必须真实存在，否则等于给读者一张错地图。
    """
    extra = [SPEC_LEGACY_DIR / "README.md"]
    return md_files() + [p for p in extra if p.exists()]


def parse_csv(path: Path) -> list[dict[str, str]]:
    with path.open(encoding="utf-8-sig", newline="") as fh:
        return list(csv.DictReader(fh))


def rel(path: Path) -> str:
    return str(path).replace(os.sep, "/")


# --------------------------------------------------------------------------
# C01 链接完整性
# --------------------------------------------------------------------------


def check_links(report: Report) -> None:
    total = 0
    for md in link_files():
        text = read_text(md)
        for m in re.finditer(r"(?<!!)\[([^\]]*)\]\(([^)\s]+)\)", text):
            target = m.group(2).strip()
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            target = target.split("#", 1)[0]
            if not target:
                continue
            total += 1
            decoded = urllib.parse.unquote(target)
            resolved = (md.parent / decoded).resolve()
            # 只校验文档集内部链接；指向仓库其他目录（../../）的链接由各目录自检
            if SPEC_DIR.resolve() not in resolved.parents and resolved != SPEC_DIR.resolve():
                continue
            if not resolved.exists():
                report.error(
                    "C01",
                    f"断链 -> {target}",
                    f"{md.name} 第 {text[: m.start()].count(chr(10)) + 1} 行",
                )
    report.stats["links"] = total


# --------------------------------------------------------------------------
# C02 版本头
# --------------------------------------------------------------------------


def check_headers(report: Report) -> None:
    for md in header_files():
        head = "\n".join(read_text(md).splitlines()[:12])
        # README 是 v1.3 合并基线的入口，版本头单独校验（spec 谱系已冻结）
        version, date = (BASELINE_VERSION, BASELINE_DATE) if md.name == "README.md" else (EXPECTED_VERSION, EXPECTED_DATE)
        if version not in head:
            report.error("C02", f"缺少版本头 {version}", md.name)
        if date not in head:
            report.error("C02", f"缺少日期 {date}", md.name)


# --------------------------------------------------------------------------
# C03 / C04 ADR 与 OPEN 编号
# --------------------------------------------------------------------------


def check_adr(report: Report) -> None:
    path = SPEC_LEGACY_DIR / "05-ADR与待决事项.md"
    if not path.exists():
        report.error("C03", "缺少 05-ADR与待决事项.md")
        return
    text = read_text(path)

    # 索引表行：| 001 | 主题 | 决定 | 状态 |
    indexed = {m.group(1) for m in re.finditer(r"^\|\s*(\d{3})\s*\|", text, re.M)}
    # 详情标题：### ADR-001 xxx
    detailed = {m.group(1) for m in re.finditer(r"^###\s+ADR-(\d{3})\b", text, re.M)}

    expected = {f"{i:03d}" for i in range(1, EXPECTED_ADRS + 1)}
    if indexed != expected:
        missing = sorted(expected - indexed)
        extra = sorted(indexed - expected)
        report.error("C03", f"ADR 索引不完整 missing={missing} extra={extra}", path.name)
    if detailed != indexed:
        report.error(
            "C03",
            f"ADR 索引与详情不一致 only_index={sorted(indexed - detailed)} "
            f"only_detail={sorted(detailed - indexed)}",
            path.name,
        )
    report.stats["adr"] = len(detailed)


def check_open(report: Report) -> None:
    path = SPEC_LEGACY_DIR / "05-ADR与待决事项.md"
    if not path.exists():
        return
    text = read_text(path)
    ids = {m.group(1) for m in re.finditer(r"OPEN-(\d{3})", text)}
    expected = {f"{i:03d}" for i in range(1, EXPECTED_OPENS + 1)}
    if ids != expected:
        report.error(
            "C04",
            f"OPEN 编号不连续 missing={sorted(expected - ids)} extra={sorted(ids - expected)}",
            path.name,
        )
    # 每个 OPEN 必须给出默认决策与关闭证据（表格列）
    table_rows = re.findall(r"^\|\s*(OPEN-\d{3})\s*\|(.+)$", text, re.M)
    for oid, rest in table_rows:
        cols = [c.strip() for c in rest.split("|")]
        if len(cols) < 4:
            report.error("C04", f"{oid} 缺少默认决策/关闭证据/阻断范围列", path.name)
            continue
        if not cols[1] or cols[1] in ("-", "—"):
            report.error("C04", f"{oid} 默认决策为空", path.name)
        if not cols[2] or cols[2] in ("-", "—"):
            report.error("C04", f"{oid} 关闭证据为空", path.name)
    report.stats["open"] = len(ids)


# --------------------------------------------------------------------------
# C05 接口矩阵门禁
# --------------------------------------------------------------------------


def check_matrix(report: Report) -> None:
    path = APPENDIX_DIR / "A-Portal接口迁移矩阵.csv"
    if not path.exists():
        report.error("C05", "缺少接口迁移矩阵")
        return
    rows = parse_csv(path)
    if len(rows) != EXPECTED_ENDPOINTS:
        report.error("C05", f"行数 {len(rows)} != {EXPECTED_ENDPOINTS}")

    columns = list(rows[0].keys()) if rows else []
    required = {
        "endpointId",
        "category",
        "controller",
        "method",
        "path",
        "riskClass",
        "currentSource",
        "disposition",
        "targetApiOrGold",
        "phase",
        "owner",
        "switch",
        "contractTest",
        "rollback",
        "reason",
        "description",
    }
    missing_cols = required - set(columns)
    if missing_cols:
        report.error("C05", f"缺少列 {sorted(missing_cols)}")

    seen_ids: set[str] = set()
    for idx, row in enumerate(rows, start=2):
        eid = row.get("endpointId", "")
        loc = f"{path.name}:{idx}"
        if not eid:
            report.error("C05", "endpointId 为空", loc)
            continue
        if eid in seen_ids:
            report.error("C05", f"endpointId 重复 {eid}", loc)
        seen_ids.add(eid)

        for col in columns:
            if not (row.get(col) or "").strip():
                report.error("C05", f"{eid} 列 {col} 为空", loc)

        disp = row.get("disposition", "")
        if disp not in DISPOSITIONS:
            report.error("C05", f"{eid} 非法处置码 {disp}", loc)
        if row.get("riskClass", "") not in RISK_CLASSES:
            report.error("C05", f"{eid} 非法风险级 {row.get('riskClass')}", loc)

        if disp in ("MIGRATE", "ADAPT"):
            if not row.get("targetApiOrGold", "").startswith("/api/"):
                report.error("C05", f"{eid} {disp} 目标不是 /api/*", loc)
            if not row.get("contractTest", "").startswith("CT-"):
                report.error("C05", f"{eid} {disp} 缺少 CT-* 契约测试", loc)

        if disp in ("KEEP", "OUT_OF_SCOPE"):
            if not row.get("reason", "").strip():
                report.error("C05", f"{eid} {disp} 缺少理由", loc)

    report.stats["endpoints"] = len(rows)
    report.stats["disposition"] = _count(rows, "disposition")


def _count(rows: Iterable[dict[str, str]], key: str) -> dict[str, int]:
    out: dict[str, int] = {}
    for row in rows:
        out[row.get(key, "")] = out.get(row.get(key, ""), 0) + 1
    return out


# --------------------------------------------------------------------------
# C06 附录交叉引用
# --------------------------------------------------------------------------


def check_cross_refs(report: Report) -> None:
    d_path = APPENDIX_DIR / "D-来源注册表.json"
    if not d_path.exists():
        report.error("C06", "缺少来源注册表")
        return
    registry = json.loads(read_text(d_path))
    sources = registry.get("sources", [])
    if len(sources) != EXPECTED_SOURCES:
        report.error("C06", f"来源数 {len(sources)} != {EXPECTED_SOURCES}")

    pairs = {(s["sourceSystem"], s["sourceEventType"]) for s in sources}
    event_types = {s["eventType"] for s in sources}
    enums = registry.get("enums", {})

    # 每个来源的 operations 必须在 operation 枚举内
    for s in sources:
        for op in s.get("operations", {}).get("supported", []):
            if op not in enums.get("operation", []):
                report.error(
                    "C06",
                    f"{s['sourceSystem']}/{s['sourceEventType']} 非法 operation {op}",
                    "D-来源注册表.json",
                )

    # 每个来源必须声明主键、业务时间、保留期、SLA
    for s in sources:
        name = f"{s['sourceSystem']}/{s['sourceEventType']}"
        if not s.get("primaryKey", {}).get("columns"):
            report.error("C06", f"{name} 缺少主键列", "D-来源注册表.json")
        if not s.get("businessTime", {}).get("column"):
            report.error("C06", f"{name} 缺少业务时间列", "D-来源注册表.json")
        if s.get("retentionDays") is None:
            report.error("C06", f"{name} 缺少保留期", "D-来源注册表.json")
        if not s.get("sla", {}).get("maxLatencyMinutes"):
            report.error("C06", f"{name} 缺少延迟 SLA", "D-来源注册表.json")

    # 指标端点必须出现在 OpenAPI 契约里
    f_path = APPENDIX_DIR / "F-portal-metrics-openapi.yaml"
    openapi_paths: set[str] = set()
    if f_path.exists():
        try:
            import yaml  # type: ignore

            spec = yaml.safe_load(read_text(f_path))
            openapi_paths = set((spec.get("paths") or {}).keys())
        except ImportError:
            openapi_paths = set(re.findall(r"^\s{2}(/\S+):", read_text(f_path), re.M))

    c_path = APPENDIX_DIR / "C-指标注册表.csv"
    if c_path.exists():
        metrics = parse_csv(c_path)
        if len(metrics) != EXPECTED_METRICS:
            report.error("C06", f"指标数 {len(metrics)} != {EXPECTED_METRICS}")
        metric_ids = [m["metricId"] for m in metrics]
        if len(metric_ids) != len(set(metric_ids)):
            dup = [x for x in metric_ids if metric_ids.count(x) > 1]
            report.error("C06", f"指标 ID 重复 {sorted(set(dup))}", "C-指标注册表.csv")
        wildcard = 0
        for m in metrics:
            endpoint = m.get("端点", "").strip()
            if endpoint and openapi_paths:
                # 03 §6 约定：指标注册表省略公共前缀 /api/v1，此处两种写法都接受
                candidates = {endpoint, API_PREFIX + endpoint}
                if not (candidates & openapi_paths):
                    if "*" in endpoint or not endpoint.isascii():
                        # 跨切面指标（导出/新鲜度），无单一端点，只做提示
                        wildcard += 1
                        report.warn(
                            "C06",
                            f"{m['metricId']} 端点 {endpoint} 为跨切面指标，"
                            "未绑定单一 OpenAPI 路径",
                            "C-指标注册表.csv",
                        )
                    else:
                        report.error(
                            "C06",
                            f"{m['metricId']} 端点 {endpoint} 未在 OpenAPI 中定义",
                            "C-指标注册表.csv",
                        )
            if not m.get("阈值", "").strip():
                report.error("C06", f"{m['metricId']} 缺少阈值", "C-指标注册表.csv")
            if not m.get("去重键", "").strip():
                report.error("C06", f"{m['metricId']} 缺少去重键", "C-指标注册表.csv")
        report.stats["wildcard_metrics"] = wildcard

    # 字段映射中的来源类别必须能在注册表命中
    b_path = APPENDIX_DIR / "B-字段映射与兼容矩阵.csv"
    if b_path.exists():
        mappings = parse_csv(b_path)
        if len(mappings) != EXPECTED_FIELD_MAPPINGS:
            report.error("C06", f"字段映射 {len(mappings)} != {EXPECTED_FIELD_MAPPINGS}")
        for m in mappings:
            if not m.get("v1字段", "").strip():
                report.error("C06", f"字段映射第 {m.get('序号')} 行缺少 v1 字段")
            if not m.get("golden测试", "").strip():
                report.error("C06", f"字段映射第 {m.get('序号')} 行缺少 golden 用例")

    # Provider 数量
    h_path = APPENDIX_DIR / "H-Provider-Catalog.csv"
    if h_path.exists():
        providers = parse_csv(h_path)
        if len(providers) != EXPECTED_PROVIDERS:
            report.error("C06", f"Provider 数 {len(providers)} != {EXPECTED_PROVIDERS}")

    # 保留矩阵
    g_path = APPENDIX_DIR / "G-数据保留与PII矩阵.csv"
    if g_path.exists():
        retention = parse_csv(g_path)
        if len(retention) != EXPECTED_RETENTION_CLASSES:
            report.error(
                "C06", f"保留类别 {len(retention)} != {EXPECTED_RETENTION_CLASSES}"
            )
        for r in retention:
            if not r.get("PII级别", "").strip():
                report.error("C06", f"{r.get('数据类别')} 缺少 PII 级别")
            if not r.get("删除方式", "").strip():
                report.error("C06", f"{r.get('数据类别')} 缺少删除方式")

    report.stats["sources"] = len(sources)
    report.stats["event_types"] = len(event_types)
    report.stats["source_pairs"] = len(pairs)


# --------------------------------------------------------------------------
# C07 README 规模数字
# --------------------------------------------------------------------------


def check_readme_claims(report: Report) -> None:
    readme = SPEC_DIR / "README.md"
    if not readme.exists():
        return
    text = read_text(readme)
    claims = {
        "452": ("endpoints", EXPECTED_ENDPOINTS),
        "52": ("field_mappings", EXPECTED_FIELD_MAPPINGS),
        "35": ("metrics", EXPECTED_METRICS),
        "22": ("adr", EXPECTED_ADRS),
        "20": ("open", EXPECTED_OPENS),
        "12": ("sources", EXPECTED_SOURCES),
        "16": ("providers", EXPECTED_PROVIDERS),
    }
    for literal, (stat_key, expected) in claims.items():
        if literal not in text:
            report.warn("C07", f"README 未提及数字 {literal}（{stat_key}）")
            continue
        actual = report.stats.get(stat_key)
        if actual is not None and actual != expected:
            report.error(
                "C07", f"README 声称 {literal}，实际 {stat_key}={actual}", "README.md"
            )


# --------------------------------------------------------------------------
# C08 Mermaid 结构
# --------------------------------------------------------------------------


def check_mermaid(report: Report) -> None:
    total = 0
    for md in md_files():
        text = read_text(md)
        for idx, block in enumerate(re.findall(r"```mermaid(.*?)```", text, re.S), 1):
            total += 1
            lines = [ln.strip() for ln in block.splitlines() if ln.strip()]
            if not lines:
                report.error("C08", f"第 {idx} 个 mermaid 块为空", md.name)
                continue
            kind = lines[0].split()[0]

            if kind in ("flowchart", "graph"):
                depth = 0
                for ln in lines[1:]:
                    if re.match(r"^(subgraph)\b", ln):
                        depth += 1
                    elif ln == "end":
                        depth -= 1
                        if depth < 0:
                            report.error(
                                "C08", f"第 {idx} 个 flowchart 出现多余 end", md.name
                            )
                            break
                if depth != 0:
                    report.error(
                        "C08", f"第 {idx} 个 flowchart subgraph/end 不平衡 ({depth})", md.name
                    )
            elif kind == "sequenceDiagram":
                depth = 0
                for ln in lines[1:]:
                    head = ln.split()[0] if ln.split() else ""
                    if head in SEQUENCE_BLOCK_OPENERS:
                        depth += 1
                    elif ln == "end":
                        depth -= 1
                        if depth < 0:
                            report.error(
                                "C08", f"第 {idx} 个 sequence 出现多余 end", md.name
                            )
                            break
                if depth != 0:
                    report.error(
                        "C08", f"第 {idx} 个 sequence alt/par/end 不平衡 ({depth})", md.name
                    )
    report.stats["mermaid"] = total


# --------------------------------------------------------------------------
# C09 机读附录
# --------------------------------------------------------------------------


def check_machine_readable(report: Report) -> None:
    d_path = APPENDIX_DIR / "D-来源注册表.json"
    if d_path.exists():
        try:
            json.loads(read_text(d_path))
        except json.JSONDecodeError as exc:
            report.error("C09", f"JSON 解析失败: {exc}", d_path.name)

    f_path = APPENDIX_DIR / "F-portal-metrics-openapi.yaml"
    if f_path.exists():
        try:
            import yaml  # type: ignore

            spec = yaml.safe_load(read_text(f_path))
            if not str(spec.get("openapi", "")).startswith("3."):
                report.error("C09", "OpenAPI 版本不是 3.x", f_path.name)
            if not spec.get("paths"):
                report.error("C09", "OpenAPI 无 paths", f_path.name)
        except ImportError:
            report.warn("C09", "未安装 pyyaml，跳过 YAML 结构校验")
        except Exception as exc:  # noqa: BLE001
            report.error("C09", f"YAML 解析失败: {exc}", f_path.name)

    for csv_path in sorted(APPENDIX_DIR.glob("*.csv")):
        raw = csv_path.read_bytes()
        if raw.startswith(b"\xef\xbb\xbf"):
            pass  # UTF-8 BOM 是刻意保留的，便于 Excel 打开中文
        else:
            report.warn("C09", "CSV 缺少 UTF-8 BOM，Excel 可能乱码", csv_path.name)
        try:
            rows = parse_csv(csv_path)
        except Exception as exc:  # noqa: BLE001
            report.error("C09", f"CSV 解析失败: {exc}", csv_path.name)
            continue
        if not rows:
            report.error("C09", "CSV 无数据行", csv_path.name)
        widths = {len(r) for r in rows}
        if len(widths) != 1:
            report.error("C09", f"CSV 列数不一致 {sorted(widths)}", csv_path.name)


# --------------------------------------------------------------------------
# C10 DDL 表清单
# --------------------------------------------------------------------------


def check_ddl(report: Report) -> None:
    path = APPENDIX_DIR / "E-核心DDL.sql"
    if not path.exists():
        report.error("C10", "缺少核心 DDL")
        return
    text = read_text(path)
    tables = re.findall(r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z0-9_.]+)", text, re.I)
    if len(tables) != EXPECTED_DDL_TABLES:
        report.error(
            "C10",
            f"建表数 {len(tables)} != {EXPECTED_DDL_TABLES}: {tables}",
            path.name,
        )

    # 去注释后括号必须平衡
    stripped = "\n".join(ln.split("--", 1)[0] for ln in text.splitlines())
    if stripped.count("(") != stripped.count(")"):
        report.error(
            "C10",
            f"括号不平衡 ( {stripped.count('(')} vs ) {stripped.count(')')}",
            path.name,
        )

    # 每张表必须有主键或明确的注释说明为何没有
    for stmt in re.split(r";\s*\n", stripped):
        m = re.search(r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z0-9_.]+)", stmt, re.I)
        if not m:
            continue
        if "PRIMARY KEY" not in stmt.upper() and "using iceberg" not in stmt.lower():
            report.warn("C10", f"{m.group(1)} 无 PRIMARY KEY", path.name)

    report.stats["ddl_tables"] = len(tables)


# --------------------------------------------------------------------------
# C11 指标阈值规则
# --------------------------------------------------------------------------


def _expected_kind(human: str) -> str | None:
    """从人类可读阈值推断应有规则类型；无法判断时返回 None（不强制）。"""
    text = (human or "").strip().replace(" ", "")
    if not text:
        return None
    if text in ("BLOCKED", "BLOCKED_BUSINESS"):
        return "blocked"
    if text.startswith("已废弃"):
        return "none"
    if text.startswith("按0"):
        return "sla"
    if "Top-N" in text or "topn" in text.lower():
        return "topn"
    if text.endswith("pp") or "pp" in text:
        return "pp"
    if "差" in text or "分" == text[-1:]:
        return "exact"
    if "min" in text:
        return "abs"
    if text.endswith("%"):
        return "rel"
    return None


def check_metric_rules(report: Report) -> None:
    path = APPENDIX_DIR / "C-指标注册表.csv"
    if not path.exists():
        return
    rows = parse_csv(path)
    if rows and "阈值规则" not in rows[0]:
        report.error("C11", "缺少「阈值规则」列（双跑比对依赖它）", path.name)
        return

    for row in rows:
        mid = row.get("metricId", "?")
        rule_text = (row.get("阈值规则") or "").strip()
        human = (row.get("阈值") or "").strip()
        if not rule_text:
            report.error("C11", f"{mid} 阈值规则为空", path.name)
            continue
        try:
            rule = parse_rule(rule_text)
        except ValueError as exc:
            report.error("C11", f"{mid} 阈值规则无法解析: {exc}", path.name)
            continue

        # 与人类列做语义对齐，防止两列各说各话
        want = _expected_kind(human)
        if want and want != rule.kind:
            report.error(
                "C11",
                f"{mid} 阈值「{human}」应映射为 {want}，实际规则 {rule_text}（{rule.kind}）",
                path.name,
            )

        # 状态与规则必须自洽：BLOCKED_BUSINESS 必须 blocked；DEPRECATED 必须 none
        status = (row.get("status") or "").strip()
        if status == "BLOCKED_BUSINESS" and rule.kind != "blocked":
            report.error("C11", f"{mid} 状态 BLOCKED_BUSINESS 但规则是 {rule.kind}", path.name)
        if status == "DEPRECATED" and rule.kind != "none":
            report.error("C11", f"{mid} 状态 DEPRECATED 但规则是 {rule.kind}", path.name)
        if status in ("DRAFT", "APPROVED") and rule.kind in ("blocked", "none"):
            report.error("C11", f"{mid} 状态 {status} 却标为 {rule.kind}", path.name)

    # 反向：人类文本必须仍可被旧解析器理解（供没有规则列的历史数据用）
    for row in rows:
        human = (row.get("阈值") or "").strip()
        try:
            parse_tolerance(human)
        except ValueError:
            report.warn(
                "C11",
                f"{row.get('metricId')} 人类阈值「{human}」无法回退解析（不影响主路径）",
                path.name,
            )

    report.stats["metric_rules"] = len(rows)


# --------------------------------------------------------------------------
# C12 迁移集与 DDL 一致
# --------------------------------------------------------------------------


def check_migrations(report: Report) -> None:
    ddl = APPENDIX_DIR / "E-核心DDL.sql"
    mig_root = Path("deploy/sql/unified-platform")
    if not ddl.exists():
        return
    if not mig_root.exists():
        report.error("C12", "缺少 deploy/sql/unified-platform 迁移集")
        return

    ddl_tables = set(
        re.findall(
            r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z0-9_.]+)",
            read_text(ddl),
            re.I,
        )
    )

    # 迁移文件分两类，反向检查的口径不同：
    #
    #   * **手写**（ctl/V1、lake/V1）：表清单必须与附录 E 逐一对上，多一张少一张都红。
    #   * **生成**（lake/V2、V3）：由 `scripts/gen_lake_migrations.py` 从
    #     `silver.tables.TABLES` / `gold.tables.GOLD_TABLES` 派生。它的单一事实源
    #     是**代码**，不是附录 E——附录 E 是 v1.0 冻结的设计基线，只抽了三张 lake 表
    #     当样例。要求生成文件与附录 E 相等，等于要求"代码只能有附录 E 里那几张表"，
    #     既做不到也没意义。
    #
    # 生成文件不是"免检"：它由 `gen_lake_migrations.py --check` 与
    # `tests/test_lake_migrations.py` 逐字比对代码，比附录 E 的字面比对更强。
    # 这里只要求**生成器真的存在**，防止有人在手写文件头写一行"由脚本生成"
    # 就绕过反向检查——那是把门禁注释掉，不是豁免。
    GENERATED_MARKER = "gen_lake_migrations.py"
    GENERATOR = Path("car-monit-lakehouse/scripts") / GENERATED_MARKER

    mig_tables: set[str] = set()
    generated_tables: set[str] = set()
    for sql in sorted(mig_root.rglob("*.sql")):
        body = read_text(sql)
        tables = set(
            re.findall(
                r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z0-9_.]+)",
                body,
                re.I,
            )
        )
        mig_tables |= tables
        if GENERATED_MARKER in body:
            generated_tables |= tables
            if not GENERATOR.exists():
                report.error(
                    "C12",
                    f"{sql.name} 声明由 {GENERATED_MARKER} 生成，但生成器不存在",
                    str(sql),
                )

    if ddl_tables - mig_tables:
        report.error(
            "C12",
            f"迁移集缺少表 {sorted(ddl_tables - mig_tables)}",
            "deploy/sql/unified-platform",
        )
    # 反向：手写文件必须严格等于附录 E；生成文件豁免（事实源在代码里）
    hand_written = mig_tables - generated_tables
    if hand_written - ddl_tables:
        report.error(
            "C12",
            f"手写迁移存在附录 E 未定义的表 {sorted(hand_written - ddl_tables)}",
            "deploy/sql/unified-platform",
        )

    # 引擎分流：ctl.* 只能出现在 ctl/，lake.* 只能出现在 lake/
    for sql in sorted(mig_root.rglob("*.sql")):
        engine = sql.parent.name
        body = read_text(sql)
        wrong = []
        if engine == "ctl" and re.search(r"CREATE\s+TABLE\s+\S*lake\.", body, re.I):
            wrong.append("lake.*")
        if engine == "lake" and re.search(r"CREATE\s+TABLE\s+\S*ctl\.", body, re.I):
            wrong.append("ctl.*")
        if wrong:
            report.error("C12", f"{engine}/ 目录出现 {wrong} 表", sql.name)

    report.stats["migration_tables"] = len(mig_tables)
    report.stats["generated_tables"] = len(generated_tables)


# --------------------------------------------------------------------------
# 入口
# --------------------------------------------------------------------------


CHECKS = (
    ("C01", "链接完整性", check_links),
    ("C02", "版本头", check_headers),
    ("C03", "ADR 编号", check_adr),
    ("C04", "OPEN 编号", check_open),
    ("C05", "接口矩阵", check_matrix),
    ("C06", "附录交叉引用", check_cross_refs),
    ("C07", "README 规模声明", check_readme_claims),
    ("C08", "Mermaid 结构", check_mermaid),
    ("C09", "机读附录", check_machine_readable),
    ("C10", "DDL 表清单", check_ddl),
    ("C11", "指标阈值规则", check_metric_rules),
    ("C12", "迁移集一致性", check_migrations),
)


def run(root: Path) -> Report:
    report = Report()
    cwd = Path.cwd()
    os.chdir(root)
    try:
        for code, name, fn in CHECKS:
            try:
                fn(report)
            except Exception as exc:  # noqa: BLE001
                report.error(code, f"{name} 执行异常: {type(exc).__name__}: {exc}")
    finally:
        os.chdir(cwd)
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="统一平台 Spec 一致性门禁")
    parser.add_argument("--root", default=".", help="仓库根目录（默认当前目录）")
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    parser.add_argument("-q", "--quiet", action="store_true", help="只输出失败项")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    report = run(root)

    if args.json:
        print(
            json.dumps(
                {
                    "ok": report.ok,
                    "stats": report.stats,
                    "errors": [f.__dict__ for f in report.errors],
                    "warnings": [f.__dict__ for f in report.warnings],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0 if report.ok else 1

    if not args.quiet:
        print("=" * 66)
        print("统一平台 Spec 一致性门禁")
        print("=" * 66)
        for code, name, _ in CHECKS:
            bad = [f for f in report.errors if f.check == code]
            print(f"  {code} {name:<14s} {'FAIL' if bad else 'ok':>4s}  ({len(bad)} 错)")

    if report.stats:
        print("-" * 66)
        print("统计: " + "  ".join(f"{k}={v}" for k, v in report.stats.items()))

    shown = report.errors if args.quiet else report.findings
    if shown:
        print("-" * 66)
        for f in shown:
            print(f.render())

    print("=" * 66)
    print(
        f"结果: {'PASS' if report.ok else 'FAIL'}  "
        f"errors={len(report.errors)} warnings={len(report.warnings)}"
    )
    return 0 if report.ok else 1


if __name__ == "__main__":
    sys.exit(main())
