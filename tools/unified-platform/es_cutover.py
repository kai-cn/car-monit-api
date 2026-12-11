#!/usr/bin/env python3
"""ES 投影切换门禁：bootstrap → backfill → readiness+reconcile → activate → rollback。

背景
----
08 P1-11 要求"ES 五步门禁 + `REBUILD` 域 + `payloadHash` 对账"，但此前只有文字。
本工具把五步变成可执行流程，核心约束是**别名切换必须原子**、**前置条件不满足
就拒绝执行**——ES 一旦切错，检索结果会静默变成空或旧数据，比报错难查得多。

五步
----
1. bootstrap  建新索引（mapping 版本化，`engine=new` 标记）
2. backfill   全量回灌（由调用方执行，工具只校验终态）
3. readiness  就绪校验：文档数、REBUILD 域清零、payloadHash 抽样一致
4. activate   原子别名切换（单次 `_aliases` 请求，remove+add 同时生效）
5. rollback   别名切回旧索引，旧索引保留 ≥7 天

安全设计
--------
- `activate` 必须带一份 `readiness` 报告，且报告 `ok=true`、`attested_by` 非空
- 别名切换只发一个请求，不做"先删后加"（那会出现检索真空窗口）
- 所有操作写 append-only 状态文件，可审计、可续跑
- `--dry-run` 打印将要发送的请求体，不产生副作用

用法
----
    python3 tools/unified-platform/es_cutover.py plan --alias traffic --target traffic_v2
    python3 tools/unified-platform/es_cutover.py readiness --es http://es:9200 \\
        --alias traffic --target traffic_v2 --out readiness.json
    python3 tools/unified-platform/es_cutover.py activate --es http://es:9200 \\
        --alias traffic --target traffic_v2 --report readiness.json
    python3 tools/unified-platform/es_cutover.py rollback --es http://es:9200 \\
        --alias traffic --state .es-cutover/traffic.json
    python3 tools/unified-platform/es_cutover.py selftest
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

STATE_DIR = Path(".es-cutover")
OLD_INDEX_RETENTION_DAYS = 7

# 文档数允许的相对偏差（重建期间持续写入会导致轻微漂移）
COUNT_TOLERANCE = 0.001


# --------------------------------------------------------------------------
# 纯逻辑：可单测，不碰网络
# --------------------------------------------------------------------------


@dataclass
class Step:
    name: str
    description: str
    method: str
    path: str
    body: dict[str, Any] | None = None
    guard: str = ""

    def render(self) -> str:
        lines = [f"[{self.name}] {self.description}"]
        if self.guard:
            lines.append(f"  前置：{self.guard}")
        lines.append(f"  {self.method} {self.path}")
        if self.body is not None:
            lines.append("  " + json.dumps(self.body, ensure_ascii=False))
        return "\n".join(lines)


def alias_actions(alias: str, add: str, remove: list[str]) -> dict[str, Any]:
    """构造原子别名切换请求体。

    必须是**单个** POST /_aliases：分两次请求会出现"别名不存在"的检索真空窗口。
    """
    actions: list[dict[str, Any]] = []
    for index in remove:
        if index == add:
            continue
        actions.append({"remove": {"index": index, "alias": alias}})
    actions.append({"add": {"index": add, "alias": alias}})
    return {"actions": actions}


def plan(alias: str, target: str, source: str | None, mapping_version: str) -> list[Step]:
    steps = [
        Step(
            "1-bootstrap",
            f"建索引 {target}，写入 engine=new 与 mappingVersion 标记",
            "PUT",
            f"/{target}",
            {
                "settings": {"number_of_shards": 6, "number_of_replicas": 1},
                "mappings": {
                    "_meta": {"engine": "new", "mappingVersion": mapping_version},
                    "dynamic": "strict",
                },
            },
            guard="目标索引不存在（存在则说明已 bootstrap，跳过本步）",
        ),
        Step(
            "2-backfill",
            "全量回灌（由回灌作业执行，本工具只校验终态）",
            "POST",
            f"/{target}/_count",
            None,
            guard="回灌完成后目标索引文档数 ≥ 源索引",
        ),
        Step(
            "3-readiness",
            "就绪校验：文档数、REBUILD 域清零、payloadHash 抽样",
            "GET",
            f"/{target}/_count",
            None,
            guard="三项全部通过才生成 ok=true 的报告",
        ),
    ]
    if source:
        steps.append(
            Step(
                "4-activate",
                f"原子切换别名 {alias}: {source} -> {target}",
                "POST",
                "/_aliases",
                alias_actions(alias, target, [source]),
                guard="readiness 报告 ok=true 且 attested_by 非空",
            )
        )
        steps.append(
            Step(
                "5-rollback",
                f"回滚：别名 {alias} 切回 {source}，旧索引保留 ≥{OLD_INDEX_RETENTION_DAYS} 天",
                "POST",
                "/_aliases",
                alias_actions(alias, source, [target]),
                guard="仅在新索引出现未解释差异时执行",
            )
        )
    return steps


def verify_counts(source: int, target: int) -> tuple[bool, str]:
    """回灌完整性：目标不得少于源（允许微小正偏差，重建期间仍在写入）。"""
    if source == 0:
        return (target == 0), f"源为 0，目标 {target}"
    if target < source:
        short = source - target
        return False, f"目标比源少 {short} 条（{(short / source):.4%}），回灌未完成"
    drift = (target - source) / source
    if drift > COUNT_TOLERANCE:
        # 目标多于源通常是重建期间新增写入，可接受但需记录
        return True, f"目标比源多 {target - source} 条（{drift:.4%}），属重建期新增写入"
    return True, f"源 {source}，目标 {target}，一致"


def evaluate_readiness(report: dict[str, Any]) -> tuple[bool, list[str]]:
    """判定 readiness 报告是否足以支撑 activate。"""
    problems: list[str] = []

    counts = report.get("counts") or {}
    ok, detail = verify_counts(int(counts.get("source", 0)), int(counts.get("target", 0)))
    if not ok:
        problems.append(f"文档数不达标：{detail}")

    rebuild = report.get("rebuild_domain") or {}
    stale = int(rebuild.get("stale_docs", -1))
    if stale != 0:
        problems.append(f"REBUILD 域仍有 {stale} 条未重建（必须为 0）")

    hashes = report.get("payload_hash") or {}
    sampled = int(hashes.get("sampled", 0))
    matched = int(hashes.get("matched", 0))
    if sampled <= 0:
        problems.append("未做 payloadHash 抽样，无法证明内容一致")
    elif matched < sampled:
        problems.append(f"payloadHash 抽样不一致 {sampled - matched}/{sampled}")

    if not str(report.get("attested_by") or "").strip():
        problems.append("缺少 attested_by（谁确认了这次就绪）")

    if not str(report.get("mapping_version") or "").strip():
        problems.append("缺少 mapping_version，无法证明 mapping 已版本化")

    return (not problems), problems


def next_state(history: list[dict[str, Any]], event: str, **fields: Any) -> dict[str, Any]:
    entry = {
        "event": event,
        "at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        **fields,
    }
    return {"history": [*history, entry], "current": entry}


# --------------------------------------------------------------------------
# HTTP 客户端
# --------------------------------------------------------------------------


class EsError(RuntimeError):
    pass


class EsClient:
    def __init__(self, base: str, timeout: float = 15.0) -> None:
        self.base = base.rstrip("/")
        self.timeout = timeout

    def request(
        self, method: str, path: str, body: dict[str, Any] | None = None
    ) -> tuple[int, Any]:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(
            self.base + path,
            data=data,
            method=method,
            headers={"Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read().decode("utf-8")
                return resp.status, (json.loads(raw) if raw.strip() else {})
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8", "replace")
            try:
                payload = json.loads(raw)
            except json.JSONDecodeError:
                payload = {"raw": raw}
            return exc.code, payload
        except urllib.error.URLError as exc:
            raise EsError(f"无法连接 ES {self.base}: {exc.reason}") from exc

    def count(self, index: str) -> int:
        status, payload = self.request("GET", f"/{index}/_count")
        if status != 200:
            raise EsError(f"取 {index} 文档数失败 HTTP {status}: {payload}")
        return int(payload.get("count", 0))

    def alias_indices(self, alias: str) -> list[str]:
        status, payload = self.request("GET", f"/_alias/{alias}")
        if status == 404:
            return []
        if status != 200:
            raise EsError(f"取别名 {alias} 失败 HTTP {status}: {payload}")
        return sorted(payload.keys())

    def index_meta(self, index: str) -> dict[str, Any]:
        status, payload = self.request("GET", f"/{index}/_mapping")
        if status != 200:
            raise EsError(f"取 {index} mapping 失败 HTTP {status}: {payload}")
        body = payload.get(index, {})
        mappings = body.get("mappings", {})
        return mappings.get("_meta", {}) or {}

    def swap_alias(self, body: dict[str, Any], dry_run: bool) -> None:
        if dry_run:
            print("DRY-RUN POST /_aliases " + json.dumps(body, ensure_ascii=False))
            return
        status, payload = self.request("POST", "/_aliases", body)
        if status not in (200, 201):
            raise EsError(f"别名切换失败 HTTP {status}: {payload}")


# --------------------------------------------------------------------------
# 状态文件
# --------------------------------------------------------------------------


def load_state(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"history": [], "current": {}}
    return json.loads(path.read_text(encoding="utf-8"))


def save_state(path: Path, state: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


# --------------------------------------------------------------------------
# 命令
# --------------------------------------------------------------------------


def cmd_plan(args: argparse.Namespace) -> int:
    for step in plan(args.alias, args.target, args.source, args.mapping_version):
        print(step.render())
        print()
    print(f"旧索引保留 {OLD_INDEX_RETENTION_DAYS} 天后再删除；期间可随时 rollback。")
    return 0


def cmd_readiness(args: argparse.Namespace) -> int:
    client = EsClient(args.es)
    report: dict[str, Any] = {
        "alias": args.alias,
        "target": args.target,
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "mapping_version": args.mapping_version,
    }

    target_count = client.count(args.target)
    source_count = client.count(args.source) if args.source else 0
    report["counts"] = {"source": source_count, "target": target_count}

    meta = client.index_meta(args.target)
    report["target_meta"] = meta
    if meta.get("engine") != "new":
        report.setdefault("notes", []).append("目标索引 _meta.engine 不是 new")

    current = client.alias_indices(args.alias)
    report["alias_before"] = current

    # REBUILD 域与 payloadHash 抽样无法由本工具自动完成：
    # 显式要求调用方提供，缺失即判不就绪（不假装通过）。
    report["rebuild_domain"] = {"stale_docs": args.stale_docs}
    report["payload_hash"] = {"sampled": args.hash_sampled, "matched": args.hash_matched}
    report["attested_by"] = args.attested_by

    ok, problems = evaluate_readiness(report)
    report["ok"] = ok
    report["problems"] = problems

    Path(args.out).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"readiness 报告写入 {args.out}")
    print(f"结论: {'就绪' if ok else '未就绪'}")
    for p in problems:
        print(f"  - {p}")
    return 0 if ok else 1


def cmd_activate(args: argparse.Namespace) -> int:
    report_path = Path(args.report)
    if not report_path.exists():
        print(f"缺少 readiness 报告: {report_path}", file=sys.stderr)
        return 2
    report = json.loads(report_path.read_text(encoding="utf-8"))
    ok, problems = evaluate_readiness(report)
    if not ok:
        print("拒绝切换：readiness 未通过", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1

    client = EsClient(args.es)
    current = client.alias_indices(args.alias)
    if not current:
        print(f"拒绝切换：别名 {args.alias} 当前无指向，先确认基线", file=sys.stderr)
        return 1
    if current == [args.target]:
        print(f"别名已指向 {args.target}，无需切换")
        return 0
    if args.source and args.source not in current:
        print(
            f"拒绝切换：别名当前指向 {current}，与 --source {args.source} 不符",
            file=sys.stderr,
        )
        return 1

    body = alias_actions(args.alias, args.target, current)
    client.swap_alias(body, args.dry_run)

    state_path = STATE_DIR / f"{args.alias}.json"
    state = load_state(state_path)
    state = next_state(
        state.get("history", []),
        "activate",
        alias=args.alias,
        target=args.target,
        previous=current,
        report=str(report_path),
        dry_run=args.dry_run,
    )
    if not args.dry_run:
        save_state(state_path, state)
    print(f"已切换 {args.alias}: {current} -> {args.target}")
    print(f"回滚命令：--alias {args.alias} --state {state_path}")
    return 0


def cmd_rollback(args: argparse.Namespace) -> int:
    state = load_state(Path(args.state))
    current = state.get("current") or {}
    previous = current.get("previous") or []
    if not previous:
        print("状态文件里没有可回滚的目标", file=sys.stderr)
        return 2

    client = EsClient(args.es)
    live = client.alias_indices(args.alias)
    target = previous[0]
    body = alias_actions(args.alias, target, live)
    client.swap_alias(body, args.dry_run)

    state = next_state(
        state.get("history", []),
        "rollback",
        alias=args.alias,
        restored=target,
        from_indices=live,
        dry_run=args.dry_run,
    )
    if not args.dry_run:
        save_state(Path(args.state), state)
    print(f"已回滚 {args.alias}: {live} -> {target}")
    print(f"旧索引请在 {OLD_INDEX_RETENTION_DAYS} 天后确认无异常再删除")
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    client = EsClient(args.es)
    indices = client.alias_indices(args.alias)
    print(f"别名 {args.alias} -> {indices or '（无指向）'}")
    for idx in indices:
        print(f"  {idx}: count={client.count(idx)} meta={client.index_meta(idx)}")
    return 0


# --------------------------------------------------------------------------
# 自检
# --------------------------------------------------------------------------


def selftest() -> int:
    # 1) 别名切换必须原子：remove 在前、add 在后、单次请求
    body = alias_actions("a", "new", ["old1", "old2"])
    assert body["actions"][-1] == {"add": {"index": "new", "alias": "a"}}, body
    assert len([x for x in body["actions"] if "add" in x]) == 1, body
    assert len(body["actions"]) == 3, body

    # 重复移除同一个索引不应产生 remove
    body2 = alias_actions("a", "new", ["new"])
    assert body2 == {"actions": [{"add": {"index": "new", "alias": "a"}}]}, body2

    # 2) 计数判定
    assert verify_counts(100, 100)[0] is True
    assert verify_counts(100, 99)[0] is False
    assert verify_counts(100, 120)[0] is True  # 重建期新增写入
    assert verify_counts(0, 0)[0] is True
    assert verify_counts(0, 1)[0] is False

    # 3) readiness 缺项必须拒绝
    good = {
        "counts": {"source": 100, "target": 100},
        "rebuild_domain": {"stale_docs": 0},
        "payload_hash": {"sampled": 100, "matched": 100},
        "attested_by": "张工",
        "mapping_version": "v3",
    }
    ok, problems = evaluate_readiness(good)
    assert ok, problems

    for key, bad_value, expect in [
        ("counts", {"source": 100, "target": 90}, "文档数"),
        ("rebuild_domain", {"stale_docs": 3}, "REBUILD"),
        ("payload_hash", {"sampled": 100, "matched": 98}, "payloadHash"),
        ("payload_hash", {"sampled": 0, "matched": 0}, "未做"),
        ("attested_by", "", "attested_by"),
        ("mapping_version", "", "mapping_version"),
    ]:
        broken = {**good, key: bad_value}
        ok2, problems2 = evaluate_readiness(broken)
        assert not ok2, (key, bad_value)
        assert any(expect in p for p in problems2), (key, problems2)

    # 4) plan 必须包含五步且 activate/rollback 是单次 _aliases
    steps = plan("a", "t", "s", "v3")
    names = [s.name for s in steps]
    assert names == ["1-bootstrap", "2-backfill", "3-readiness", "4-activate", "5-rollback"], names
    for s in steps:
        if s.name in ("4-activate", "5-rollback"):
            assert s.path == "/_aliases" and s.method == "POST", s

    # 5) 状态追加是 append-only
    st = next_state([], "activate", alias="a")
    st = next_state(st["history"], "rollback", alias="a")
    assert [h["event"] for h in st["history"]] == ["activate", "rollback"], st

    print("ES 门禁逻辑自检: 5/5 通过")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="ES 投影切换门禁")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("plan", help="打印五步与请求体")
    p.add_argument("--alias", required=True)
    p.add_argument("--target", required=True)
    p.add_argument("--source")
    p.add_argument("--mapping-version", default="v1")
    p.set_defaults(func=cmd_plan)

    p = sub.add_parser("readiness", help="生成就绪报告")
    p.add_argument("--es", required=True)
    p.add_argument("--alias", required=True)
    p.add_argument("--target", required=True)
    p.add_argument("--source")
    p.add_argument("--mapping-version", required=True)
    p.add_argument("--stale-docs", type=int, default=-1, help="REBUILD 域剩余未重建文档数")
    p.add_argument("--hash-sampled", type=int, default=0)
    p.add_argument("--hash-matched", type=int, default=0)
    p.add_argument("--attested-by", default="")
    p.add_argument("--out", required=True)
    p.set_defaults(func=cmd_readiness)

    p = sub.add_parser("activate", help="原子切换别名")
    p.add_argument("--es", required=True)
    p.add_argument("--alias", required=True)
    p.add_argument("--target", required=True)
    p.add_argument("--source")
    p.add_argument("--report", required=True)
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(func=cmd_activate)

    p = sub.add_parser("rollback", help="回滚别名")
    p.add_argument("--es", required=True)
    p.add_argument("--alias", required=True)
    p.add_argument("--state", required=True)
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(func=cmd_rollback)

    p = sub.add_parser("status", help="查看别名指向")
    p.add_argument("--es", required=True)
    p.add_argument("--alias", required=True)
    p.set_defaults(func=cmd_status)

    p = sub.add_parser("selftest", help="纯逻辑自检")
    p.set_defaults(func=lambda _a: selftest())

    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except EsError as exc:
        print(f"ES 操作失败: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
