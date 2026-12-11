#!/usr/bin/env python3
"""容量/成本模型复算与文档对拍。

单一事实源：docs/unified-platform/model/platform-model.yaml
文档中被 <!-- MODEL:xxx --> 包裹的表格由本工具渲染；--check 时任何漂移都会失败。

用法：
  python3 tools/unified-platform/model_check.py            # 打印复算结果
  python3 tools/unified-platform/model_check.py --check    # CI 门禁（漂移/约束/DDL 保留期）
  python3 tools/unified-platform/model_check.py --write    # 回写文档中的生成块
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    sys.exit("需要 pyyaml：pip install pyyaml")

ROOT = Path(__file__).resolve().parents[2]
DOCS = ROOT / "docs/unified-platform"
MODEL = DOCS / "model/platform-model.yaml"
TIB = 1024 ** 4
GIB = 1024 ** 3


def load() -> dict:
    return yaml.safe_load(MODEL.read_text(encoding="utf-8"))


def compute(m: dict) -> dict:
    i, s, p, c = m["inputs"], m["sizing"], m["prices"], m["constraints"]
    n, pk, peak_days = i["events_per_day_normal"], i["events_per_day_peak"], i["peak_days_per_year"]
    normal_days = 365 - peak_days
    avg_events = (normal_days * n + peak_days * pk) / 365
    avg_images = (normal_days * n * i["images_per_capture_normal"] + peak_days * pk * i["images_per_capture_peak"]) / 365
    media_tib_day = avg_images * i["image_bytes"] / TIB

    r = {}
    r["avg_events_day"] = avg_events
    r["avg_images_day"] = avg_images
    r["avg_event_gib_day"] = avg_events * i["avg_event_bytes"] / GIB
    r["peak_event_gib_day"] = pk * i["avg_event_bytes"] / GIB
    r["media_tib_day"] = media_tib_day
    r["media_pib_year"] = media_tib_day * 365 / 1024

    # 结构化 BOM（TiB）
    bom = {}
    bom["kafka"] = pk * i["avg_event_bytes"] * m["retention"]["kafka_days"] * s["kafka_replicas"] / TIB
    bom["gaussdb"] = pk * m["retention"]["gaussdb_days"] * s["gaussdb_row_bytes"] * s["gaussdb_index_factor"] * s["gaussdb_replicas"] / TIB
    bom["es"] = pk * m["retention"]["es_days"] * s["es_doc_bytes"] * s["es_disk_factor"] * s["es_replicas"] / TIB
    mixed_rows = (peak_days * pk + (m["retention"]["starrocks_detail_days"] - peak_days) * n)
    bom["sr_detail"] = mixed_rows * s["starrocks_row_bytes"] * s["starrocks_replicas"] * s["starrocks_overhead"] / TIB
    bom["sr_agg"] = 0.30
    bronze = (normal_days * n + peak_days * pk) * i["avg_event_bytes"] * s["iceberg_compression"] * (m["retention"]["iceberg_bronze_days"] / 365) / TIB
    bom["bronze"] = bronze
    bom["silver"] = bronze * s["iceberg_silver_factor"]
    bom["gold"] = bom["silver"] * s["iceberg_gold_factor"]
    bom["snapshot"] = (bom["bronze"] + bom["silver"] + bom["gold"]) * s["iceberg_snapshot_factor"]
    r["bom"] = bom
    r["bom_resident"] = sum(v for k, v in bom.items() if k != "snapshot")
    r["bom_total"] = sum(bom.values())
    r["sr_detail_rows"] = mixed_rows
    r["es_docs"] = pk * m["retention"]["es_days"]

    # 图片分层（TiB）
    media = {
        "hot": avg_images * m["retention"]["media_hot_days"] * i["image_bytes"] / TIB,
        "warm": avg_images * m["retention"]["media_warm_days"] * i["image_bytes"] / TIB,
        "cold": avg_images * m["retention"]["media_cold_days"] * i["image_bytes"] / TIB,
        "evidence": m["capacity"]["evidence_tib"],
    }
    media["year"] = media["hot"] + media["warm"] + media["cold"]
    r["media"] = media

    # 对象数
    r["objects_day"] = avg_images * 2  # 原图 + 预生成缩略图
    r["objects_year"] = r["objects_day"] * 365
    r["objects_3y"] = r["objects_year"] * 3
    r["buckets_per_year"] = r["objects_year"] / c["max_objects_per_bucket"]

    # 成本（元/月）
    cost = {}
    cost["compute"] = p["compute_month"]
    cost["cross_az"] = p["cross_az_month"]
    cost["network"] = p["network_month"]
    cost["structured"] = r["bom_resident"] * 1024 * p["obs_standard_gib_month"]
    cost["media_a"] = media["hot"] * 1024 * p["obs_standard_gib_month"] + media["warm"] * 1024 * p["obs_ia_gib_month"]
    cost["media_b"] = cost["media_a"] + media["cold"] * 1024 * p["obs_archive_gib_month"]
    cost["media_c"] = cost["media_b"] + media["evidence"] * 1024 * p["obs_archive_gib_month"]
    cost["backup"] = p["backup_month"]
    r["cost"] = cost
    r["month_a"] = sum(cost[k] for k in ("compute", "cross_az", "network", "structured", "media_a", "backup"))
    r["month_b"] = sum(cost[k] for k in ("compute", "cross_az", "network", "structured", "media_b", "backup"))
    r["month_c"] = sum(cost[k] for k in ("compute", "cross_az", "network", "structured", "media_c", "backup"))
    r["year_a"] = r["month_a"] * 12 * (1 + p["contingency"]) / 10000
    r["year_b"] = r["month_b"] * 12 * (1 + p["contingency"]) / 10000
    r["year_c"] = r["month_c"] * 12 * (1 + p["contingency"]) / 10000

    # TCO（万元，3 年）
    one_off = (p["build_person_days"] * p["person_day"] + 500_000 + 200_000) / 10000
    run_hr = p["run_fte"] * p["run_fte_cost_year"] * 3 / 10000
    r["tco_a"] = r["year_a"] * 3 + one_off + run_hr
    r["tco_b"] = r["year_b"] * 3 + one_off + run_hr
    r["tco_c"] = r["year_c"] * 3 + one_off + run_hr

    # Kafka 容量约束：设计上限 20k/s 下 7 天是否装得下
    ceiling = 20_000
    kafka_need = ceiling * i["avg_event_bytes"] * 86400 * m["retention"]["kafka_days"] * s["kafka_replicas"] / TIB
    r["kafka_ceiling_need"] = kafka_need
    r["kafka_raw"] = s["kafka_broker_raw_tib"] * s["kafka_brokers"]
    r["kafka_ok"] = kafka_need < r["kafka_raw"] * 0.8
    return r


def fmt(x: float, nd: int = 1) -> str:
    return f"{x:,.{nd}f}"


def render_bom(r: dict, m: dict) -> str:
    b = r["bom"]
    rows = [
        ("Kafka（峰值日 × 7 天 × 3 副本）", b["kafka"], "峰值日"),
        ("openGauss 7（1 亿/日 × 3 天，含索引与主备）", b["gaussdb"], "峰值日"),
        ("Elasticsearch（7 亿文档，ngram 倒排 × 2 副本）", b["es"], "峰值日"),
        ("StarRocks 明细（混合 90 天）", b["sr_detail"], "混合"),
        ("StarRocks 聚合（13 个月）", b["sr_agg"], "混合"),
        ("Iceberg Bronze（3 年，ZSTD）", b["bronze"], "混合年"),
        ("Iceberg Silver（Bronze × 1.5）", b["silver"], "混合年"),
        ("Iceberg Gold（Silver × 5%）", b["gold"], "混合年"),
        ("快照/合并临时（不常驻，7 天）", b["snapshot"], "临时"),
    ]
    out = ["| 层 | 容量（TiB） | 口径 |", "|---|---:|---|"]
    for name, val, scope in rows:
        out.append(f"| {name} | {fmt(val, 2)} | {scope} |")
    out.append(f"| **常驻小计** | **{fmt(r['bom_resident'], 2)}** | 不含快照临时 |")
    out.append(f"| **含临时峰值** | **{fmt(r['bom_total'], 2)}** | 含快照/合并 |")
    return "\n".join(out)


def render_media(r: dict, m: dict) -> str:
    m = r["media"]
    rows = [
        ("热 30 天（Standard）", m["hot"]),
        ("温 60 天（IA）", m["warm"]),
        ("冷 275 天（Archive）", m["cold"]),
        ("证据 WORM 3 年（Archive）", m["evidence"]),
    ]
    out = ["| 层 | 容量（TiB） |", "|---|---:|"]
    for name, val in rows:
        out.append(f"| {name} | {fmt(val, 1)} |")
    out.append(f"| **90 天滚动合计** | **{fmt(m['hot'] + m['warm'], 1)}** |")
    out.append(f"| **1 年合计（含冷层）** | **{fmt(m['year'], 1)}** |")
    out.append(f"| **混合场景 C（含证据）** | **{fmt(m['year'] + m['evidence'], 1)}** |")
    return "\n".join(out)


def render_cost(r: dict, m: dict) -> str:
    c = r["cost"]
    rows = [
        ("计算（83 节点，含机电与支持）", c["compute"]),
        ("跨 AZ 流量（占位待询价）", c["cross_az"]),
        ("CDN / 回源 / 专线", c["network"]),
        ("OBS 结构化", c["structured"]),
        ("OBS 图片（90 天滚动）", c["media_a"]),
        ("OBS 图片（混合 C：含冷层与证据）", c["media_c"]),
        ("备份 / 导出 / 日志", c["backup"]),
    ]
    out = ["| 项 | 月成本（元） |", "|---|---:|"]
    for name, val in rows:
        out.append(f"| {name} | {val:,.0f} |")
    out.append(f"| **场景 A 月合计（90 天滚动）** | **{r['month_a']:,.0f}** |")
    out.append(f"| **场景 B 月合计（1 年全量）** | **{r['month_b']:,.0f}** |")
    out.append(f"| **场景 C 月合计（混合 + 证据）** | **{r['month_c']:,.0f}** |")
    out.append(f"| **场景 A 年成本（含 10% 预备费）** | **{r['year_a']:,.0f} 万元** |")
    out.append(f"| **场景 B 年成本（含 10% 预备费）** | **{r['year_b']:,.0f} 万元** |")
    out.append(f"| **场景 C 年成本（含 10% 预备费）** | **{r['year_c']:,.0f} 万元** |")
    out.append(f"| **场景 C 三年 TCO（含人力 900 万）** | **{r['tco_c']:,.0f} 万元** |")
    return "\n".join(out)


def render_cost_summary(r: dict, m: dict) -> str:
    rows = [
        ("A 基线", "90 天滚动", r["year_a"], r["tco_a"]),
        ("B 合规", "1 年全量", r["year_b"], r["tco_b"]),
        ("C 混合（推荐）", "90 天 + 1 年冷层 + 证据 3 年", r["year_c"], r["tco_c"]),
    ]
    out = ["| 场景 | 图片保留 | 年成本（含 10% 预备费） | 三年 TCO（含人力） |", "|---|---|---:|---:|"]
    for name, keep, year, tco in rows:
        bold = "**" if name.startswith("C") else ""
        out.append(f"| {bold}{name}{bold} | {keep} | {bold}{year:,.0f} 万元{bold} | {bold}{tco:,.0f} 万元{bold} |")
    return "\n".join(out)


def render_retention_price(r: dict, m: dict) -> str:
    day_tib = r["media_tib_day"]
    p = m["prices"]
    out = ["| 保留 | 容量（TiB） | 月成本（元） | 相对基准 |", "|---|---:|---:|---:|"]
    base = None
    for days in (90, 180, 365):
        hot = day_tib * min(30, days)
        warm = day_tib * max(0, min(days - 30, 60))
        cold = day_tib * max(0, days - 90)
        cost = (hot * 1024 * p["obs_standard_gib_month"] + warm * 1024 * p["obs_ia_gib_month"]
                + cold * 1024 * p["obs_archive_gib_month"])
        base = base or cost
        out.append(f"| {days} 天 | {hot + warm + cold:,.0f} | {cost:,.0f} | {'基准' if days == 90 else f'+{(cost/base-1)*100:.0f}%'} |")
    return "\n".join(out)


BLOCKS = {"capacity.bom": render_bom, "capacity.media": render_media,
          "cost.scenario": render_cost, "cost.retention": render_retention_price,
          "cost.summary": render_cost_summary}
TARGETS = {
    "capacity.bom": [DOCS / "v1.0/08-容量与成本测算.md"],
    "capacity.media": [DOCS / "v1.0/05-对象存储与图片方案.md", DOCS / "v1.0/08-容量与成本测算.md"],
    "cost.scenario": [DOCS / "v1.0/08-容量与成本测算.md"],
    "cost.retention": [DOCS / "v1.0/08-容量与成本测算.md"],
    "cost.summary": [DOCS / "v1.0/01-概要设计.md"],
}


def replace_block(text: str, key: str, body: str) -> str:
    begin, end = f"<!-- MODEL:{key}:BEGIN -->", f"<!-- MODEL:{key}:END -->"
    pat = re.compile(re.escape(begin) + r".*?" + re.escape(end), re.S)
    new = f"{begin}\n{body}\n{end}"
    if not pat.search(text):
        raise SystemExit(f"文档缺少生成块标记：{key}")
    return pat.sub(lambda _: new, text, count=1)


def check_constraints(m: dict, r: dict) -> list[str]:
    errs = []
    c = m["constraints"]
    if r["objects_year"] > c["max_objects_per_bucket"]:
        scheme = c.get("bucket_scheme", "year")
        buckets = {"year": 1, "quarter": 4, "month": 12}.get(scheme, 1)
        per_bucket = r["objects_year"] / buckets
        if per_bucket > c["max_objects_per_bucket"]:
            errs.append(f"按 {scheme} 分桶后单桶 {per_bucket/1e8:.0f} 亿对象，仍超过阈值 "
                        f"{c['max_objects_per_bucket']/1e8:.0f} 亿")
    docs_per_shard = r["es_docs"] / (c["es_shards_per_day"] * m["retention"]["es_days"])
    if docs_per_shard > c["max_es_docs_per_shard"]:
        errs.append(f"ES 单分片 {docs_per_shard/1e6:.1f}M 文档 超过阈值 {c['max_es_docs_per_shard']/1e6:.0f}M")
    rows = m["inputs"]["events_per_day_peak"] * m["retention"]["gaussdb_days"]
    if rows > c["max_gaussdb_rows_online"]:
        errs.append(f"openGauss 在线行数 {rows/1e8:.1f} 亿 超过阈值 {c['max_gaussdb_rows_online']/1e8:.1f} 亿")
    if not r["kafka_ok"] and c.get("kafka_sizing_basis") != "peak_day":
        errs.append(f"Kafka 设计上限 20k/s × 7 天需 {r['kafka_ceiling_need']:.1f} TiB，"
                    f"裸盘仅 {r['kafka_raw']:.1f} TiB（80% 水位 {r['kafka_raw']*0.8:.1f} TiB）")
    return errs


def check_ddl(m: dict) -> list[str]:
    errs = []
    sql01 = (DOCS / "v1.0/sql/01_opengauss_ddl.sql").read_text(encoding="utf-8")
    m1 = re.search(r"\('opengauss_online',\s*(\d+)", sql01)
    if not m1 or int(m1.group(1)) != m["retention"]["gaussdb_days"]:
        errs.append(f"openGauss 保留期配置与模型不一致：{m1.group(1) if m1 else 'missing'}")
    if "lh_drop_partitions(p_keep_days int DEFAULT NULL)" not in sql01:
        errs.append("lh_drop_partitions 必须从 lh_retention_config 读取保留期（DEFAULT NULL）")
    sql03 = (DOCS / "v1.0/sql/03_starrocks_ddl.sql").read_text(encoding="utf-8")
    for layer, key in (("detail", "starrocks_detail_days"), ("agg_5m", "starrocks_agg_5m_days")):
        mm = re.search(rf"\('{layer}',\s*(\d+)", sql03)
        if not mm or int(mm.group(1)) != m["retention"][key]:
            errs.append(f"StarRocks {layer} 保留期与模型不一致：{mm.group(1) if mm else 'missing'}")
    return errs


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--write", action="store_true")
    args = ap.parse_args(argv)

    m = load()
    r = compute(m)

    print(f"日均事件 {r['avg_events_day']/1e6:.2f}M  日均图片 {r['avg_images_day']/1e6:.2f}M  "
          f"图片日增 {r['media_tib_day']:.2f} TiB  年增 {r['media_pib_year']:.2f} PiB")
    print(f"结构化常驻 {r['bom_resident']:.2f} TiB（含临时 {r['bom_total']:.2f} TiB）  "
          f"对象 {r['objects_day']/1e6:.1f}M/日 = {r['objects_year']/1e8:.1f} 亿/年")
    print(f"场景 A {r['year_a']:.0f} 万元/年；场景 C {r['year_c']:.0f} 万元/年；C 三年 TCO {r['tco_c']:.0f} 万元")
    print(f"Kafka 设计上限 7 天需 {r['kafka_ceiling_need']:.1f} TiB / 裸盘 {r['kafka_raw']:.1f} TiB → "
          f"{'OK' if r['kafka_ok'] else '不足'}")

    if args.write:
        for key, render in BLOCKS.items():
            for path in TARGETS[key]:
                txt = path.read_text(encoding="utf-8")
                if f"<!-- MODEL:{key}:BEGIN -->" not in txt:
                    continue
                path.write_text(replace_block(txt, key, render(r, m)), encoding="utf-8")
                print(f"已回写 {path.relative_to(ROOT)} ← {key}")

    if args.check:
        errs = []
        for key, render in BLOCKS.items():
            for path in TARGETS[key]:
                txt = path.read_text(encoding="utf-8")
                begin, end = f"<!-- MODEL:{key}:BEGIN -->", f"<!-- MODEL:{key}:END -->"
                mm = re.search(re.escape(begin) + r"(.*?)" + re.escape(end), txt, re.S)
                if not mm:
                    errs.append(f"{path.name} 缺少生成块 {key}")
                elif mm.group(1).strip() != render(r, m).strip():
                    errs.append(f"{path.name} 的 {key} 与模型不一致（运行 --write 重算）")
        errs += check_constraints(m, r)
        errs += check_ddl(m)
        if errs:
            print("\n门禁失败：")
            for e in errs:
                print(f"  ✗ {e}")
            return 1
        print("\n门禁通过：容量/成本/保留期与模型一致，约束满足。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
