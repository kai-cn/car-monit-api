#!/usr/bin/env python3
"""版本基线一致性门禁。

背景：仓库里曾同时存在三套版本口径（flink/23 实测、湖仓设计规划、落地采购），
互相差两个大版本。v1.4 起 `v1.0/14-版本基线与镜像清单.md` 是唯一事实源，
本脚本在 CI 拦截三类回退：

  V01 设计文档里重新出现旧版本口径（Kafka 3.7+ / Redis 7 / ES 8.x / GaussDB）
  V02 版本基线文档缺少关键组件
  V03 DDL 验证台的引擎下限与版本基线不一致

历史评审归档（reviews/v1.2-*、v1.3-*、roundtable/）是证据，不参与检查。
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOCS = ROOT / "docs/unified-platform"
BASELINE = DOCS / "v1.0/14-版本基线与镜像清单.md"
HARNESS = ROOT / "tools/unified-platform/ddl_harness.py"

# 旧口径 -> (说明, 同行出现该新版本则视为候选列，放行)
STALE = {
    r"Kafka 3\.7\+": ("Kafka 基线是 4.4.0（flink/23 实测）", "4.4.0"),
    r"Redis 7(\.x| Cluster|\b)": ("Redis 基线是 8.2", "8.2"),
    r"ES 8\.x": ("Elasticsearch 基线是 9.5.7", "9.5.7"),
    r"\bGaussDB\b": ("产品名统一为 openGauss（目标库 7.0.0）", "openGauss"),
    r"Iceberg 1\.6\+": ("Iceberg 基线是 1.9+ / 格式 v2", "1.9"),
    r"StarRocks 3\.2\+": ("StarRocks 下限是 3.3（倒排索引）", "3.3"),
}

# 允许出现的例外（历史叙述、对比表）
ALLOW = [
    "与 v3 对比",
    "原口径",
    "历史",
]


def doc_files() -> list[Path]:
    files = [p for p in (DOCS / "v1.0").glob("*.md")]
    files.append(DOCS / "README.md")
    return sorted(files)


def main() -> int:
    errors: list[str] = []

    if not BASELINE.exists():
        print(f"✗ 缺少版本基线文档：{BASELINE.relative_to(ROOT)}")
        return 1
    baseline = BASELINE.read_text(encoding="utf-8")

    # V02 关键组件必须在基线表里
    for comp in ["openGauss", "PostgreSQL", "Kafka", "Flink", "Elasticsearch",
                 "Redis", "Iceberg", "StarRocks"]:
        if comp not in baseline:
            errors.append(f"V02 版本基线缺少组件：{comp}")

    # V01 设计文档不得回退到旧口径
    for md in doc_files():
        if md.name == BASELINE.name:
            continue
        for no, line in enumerate(md.read_text(encoding="utf-8").splitlines(), 1):
            if any(a in line for a in ALLOW):
                continue
            for pattern, (why, fresh) in STALE.items():
                if re.search(pattern, line) and fresh not in line:
                    errors.append(f"V01 {md.name}:{no} 出现旧口径 `{line.strip()[:60]}` → {why}")

    # V03 验证台引擎下限
    harness = HARNESS.read_text(encoding="utf-8")
    m_pg = re.search(r"MIN_PG\s*=\s*(\d+)", harness)
    m_og = re.search(r"MIN_OPENGAUSS\s*=\s*(\d+)", harness)
    if not m_pg or int(m_pg.group(1)) != 18:
        errors.append(f"V03 ddl_harness.MIN_PG={m_pg.group(1) if m_pg else 'missing'}，基线是 18")
    if not m_og or int(m_og.group(1)) != 7:
        errors.append(f"V03 ddl_harness.MIN_OPENGAUSS={m_og.group(1) if m_og else 'missing'}，基线是 7")
    if "18.7" not in baseline or "7.0.0" not in baseline:
        errors.append("V03 版本基线未写明 openGauss 7.0.0 / PostgreSQL 18")

    if errors:
        print("版本基线门禁失败：")
        for e in errors:
            print(f"  ✗ {e}")
        return 1
    print(f"版本基线一致：{len(doc_files())} 份文档无旧口径，验证台下限 openGauss 7 / PostgreSQL 18。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
