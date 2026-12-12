#!/usr/bin/env python3
"""事件校验器：结构 + 业务规则。

对 NDJSON 逐行校验，输出可定位到行号与规则码的报告。既用于生产者自测
（golden 样本必须先通过），也用于接入验收（新来源首批样本全量通过）。

规则
----
S*  结构：JSON 可解析、符合来源 Schema、必填字段齐全
E*  信封：eventId 前缀、sourceKey 与主键一致、operation 合法、DELETE payload 为空
V*  版本：sourceVersion / versionQuality 一致，不与注册表能力冲突
T*  时间：可解析、带时区、eventTime ≤ ingestTime + 容差、businessDate 与时区一致
H*  哈希：payloadHash 可重算且一致
P*  车牌：plateGroupKey 与 payload 车牌列规范化一致（仅告警，规范化属在线服务职责）

用法
----
    python3 tools/unified-platform/validate_events.py --selftest
    python3 tools/unified-platform/validate_events.py events.ndjson
    python3 tools/unified-platform/validate_events.py --json events.ndjson
    cat events.ndjson | python3 tools/unified-platform/validate_events.py -
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

sys.path.insert(0, str(Path(__file__).resolve().parent))

import jcs  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]
REGISTRY = REPO_ROOT / "docs/unified-platform/appendix/D-来源注册表.json"
CONTRACTS = REPO_ROOT / "contracts/unified-platform"

# eventTime 允许比 ingestTime 晚的上限：设备时钟漂移容忍（04 §5 freshness 口径）
CLOCK_SKEW = timedelta(minutes=5)

IOTDA_ALIAS = {"IOTDA": "HUAWEI_IOTDA"}


@dataclass
class Issue:
    line: int
    code: str
    level: str  # error | warn
    message: str

    def render(self) -> str:
        return f"L{self.line:<6d} {self.level.upper():5s} {self.code}  {self.message}"


def load_registry() -> dict[str, dict[str, Any]]:
    """sourceSystem.sourceEventType -> 注册表条目。"""
    data = json.loads(REGISTRY.read_text(encoding="utf-8"))
    return {f"{s['sourceSystem']}.{s['sourceEventType']}": s for s in data["sources"]}


def parse_ts(value: Any) -> datetime | None:
    if not isinstance(value, str):
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        return None
    return dt


def split_event_id(event_id: str) -> tuple[str, str, str] | None:
    """eventId -> (系统前缀, 事件类型, 主键)。主键可含冒号。"""
    parts = event_id.split(":", 2)
    if len(parts) != 3 or not all(parts):
        return None
    return parts[0], parts[1], parts[2]


def expected_source_key(src: dict[str, Any], payload: dict[str, Any]) -> str | None:
    cols = src["primaryKey"]["columns"]
    encoding = src["primaryKey"].get("encoding", "raw")
    if any(c not in payload for c in cols):
        return None
    if len(cols) == 1 and encoding == "raw":
        return str(payload[cols[0]])
    return "|".join(f"{c}={payload[c]}" for c in sorted(cols))


class Validator:
    def __init__(self, strict_hash: bool = True) -> None:
        self.registry = load_registry()
        self.strict_hash = strict_hash
        self._schemas: dict[str, Any] = {}
        self._jsonschema_available = self._probe_jsonschema()

    @staticmethod
    def _probe_jsonschema() -> bool:
        try:
            import jsonschema  # noqa: F401

            return True
        except ImportError:
            return False

    def _schema(self, key: str) -> dict[str, Any] | None:
        if key not in self._schemas:
            path = CONTRACTS / "json-schema" / "source" / f"{key}.schema.json"
            if not path.exists():
                return None
            self._schemas[key] = json.loads(path.read_text(encoding="utf-8"))
        return self._schemas[key]

    def validate(self, event: Any, line: int) -> list[Issue]:
        issues: list[Issue] = []

        def err(code: str, msg: str) -> None:
            issues.append(Issue(line, code, "error", msg))

        def warn(code: str, msg: str) -> None:
            issues.append(Issue(line, code, "warn", msg))

        # ---------- S: 结构 ----------
        if not isinstance(event, dict):
            err("S001", "不是 JSON 对象")
            return issues

        system = event.get("sourceSystem")
        event_type = event.get("sourceEventType")
        if not isinstance(system, str) or not isinstance(event_type, str):
            err("S002", "缺少 sourceSystem / sourceEventType")
            return issues

        key = f"{system}.{event_type}"
        src = self.registry.get(key)
        if src is None:
            err("S003", f"未在注册表登记的来源 {key}")
            return issues

        if self._jsonschema_available:
            schema = self._schema(key)
            if schema is None:
                err("S004", f"缺少来源 Schema: {key}.schema.json（先跑 gen_contracts.py）")
            else:
                import jsonschema

                validator = jsonschema.Draft202012Validator(schema)
                for e in sorted(validator.iter_errors(event), key=lambda x: list(x.path)):
                    path = "/".join(str(p) for p in e.path) or "(root)"
                    err("S005", f"Schema 校验失败 {path}: {e.message}")
        else:
            for field in ("schemaVersion", "eventId", "sourceKey", "operation",
                          "eventTime", "ingestTime", "payload"):
                if field not in event:
                    err("S006", f"缺少必填字段 {field}（未安装 jsonschema，做最小校验）")

        # ---------- E: 信封 ----------
        event_id = event.get("eventId")
        parsed = split_event_id(event_id) if isinstance(event_id, str) else None
        if parsed is None:
            err("E001", f"eventId 格式非法: {event_id!r}")
        else:
            prefix, etype, _ = parsed
            resolved = IOTDA_ALIAS.get(prefix, prefix)
            if resolved != system:
                err("E002", f"eventId 前缀 {prefix} 与 sourceSystem {system} 不一致")
            if etype != event_type:
                err("E003", f"eventId 事件类型 {etype} 与 sourceEventType {event_type} 不一致")

        payload = event.get("payload")
        if not isinstance(payload, dict):
            err("E004", "payload 必须是对象")
            payload = {}

        op = event.get("operation")

        # DELETE 的业务键只落在信封 sourceKey 上，payload 必须是空对象（E008）：
        # 拿空 payload 推导主键必然"缺列"，会把合法 DELETE 误判成 E005；拿非空 payload
        # 推导又只是在 E008 之上叠一条无意义的 E006。所以 DELETE 整段跳过推导，
        # sourceKey 非空由 S 组规则兜底。语义与 Java 运行时 EventValidator.checkSourceKey 对齐。
        if op != "DELETE":
            source_key = event.get("sourceKey")
            want_key = expected_source_key(src, payload)
            if want_key is None:
                missing = [c for c in src["primaryKey"]["columns"] if c not in payload]
                err("E005", f"payload 缺少主键列 {missing}")
            elif source_key != want_key:
                err("E006", f"sourceKey={source_key!r} 与主键推导值 {want_key!r} 不一致")

        allowed = src["operations"]["supported"]
        if op not in allowed:
            err("E007", f"operation={op!r} 不在该来源能力 {allowed} 内")
        if op == "DELETE" and payload:
            err("E008", "DELETE 的 payload 必须为空对象")

        # ---------- V: 版本 ----------
        version = event.get("sourceVersion")
        quality = event.get("versionQuality")
        if version in (None, ""):
            if quality != "SOURCE_VERSION_UNKNOWN":
                err("V001", f"无 sourceVersion 时 versionQuality 必须是 SOURCE_VERSION_UNKNOWN，实为 {quality!r}")
        else:
            if quality != "ORDERED":
                err("V002", f"有 sourceVersion 时 versionQuality 必须是 ORDERED，实为 {quality!r}")

        # ---------- T: 时间 ----------
        tz_name = event.get("sourceTimeZone") or src["businessTime"]["timezone"]
        try:
            tz = ZoneInfo(tz_name)
        except (ZoneInfoNotFoundError, ValueError):
            err("T001", f"未知时区 {tz_name!r}")
            tz = None

        event_time = parse_ts(event.get("eventTime"))
        ingest_time = parse_ts(event.get("ingestTime"))
        if event_time is None:
            err("T002", f"eventTime 无法解析为带时区时间: {event.get('eventTime')!r}")
        if ingest_time is None:
            err("T003", f"ingestTime 无法解析为带时区时间: {event.get('ingestTime')!r}")
        if event_time and ingest_time:
            if event_time - ingest_time > CLOCK_SKEW:
                err(
                    "T004",
                    f"eventTime 比 ingestTime 晚 {event_time - ingest_time}，超过时钟漂移容忍 {CLOCK_SKEW}",
                )
            if ingest_time - event_time > timedelta(days=7):
                warn("T005", f"eventTime 比 ingestTime 早 {ingest_time - event_time}，疑似补传")

        business_date = event.get("businessDate")
        if business_date and event_time and tz:
            want = event_time.astimezone(tz).date().isoformat()
            if business_date != want:
                err("T006", f"businessDate={business_date} 与 eventTime 在 {tz_name} 下的日期 {want} 不一致")

        # ---------- H: 哈希 ----------
        declared = event.get("payloadHash")
        if declared:
            try:
                actual = jcs.payload_hash(event)
            except jcs.JcsError as exc:
                err("H001", f"payloadHash 无法计算: {exc}")
            else:
                if declared != actual:
                    level_err = "H002" if self.strict_hash else "H003"
                    msg = f"payloadHash 不一致 声明={declared} 实际={actual}"
                    if self.strict_hash:
                        err(level_err, msg)
                    else:
                        warn(level_err, msg)

        # ---------- P: 车牌 ----------
        plate_col = src["plate"]["column"]
        if plate_col and plate_col in payload:
            raw_plate = str(payload[plate_col])
            group = event.get("plateGroupKey")
            if group is None:
                warn("P001", f"payload 有车牌列 {plate_col} 但信封缺 plateGroupKey")
            elif group != raw_plate:
                # 规范化（去空格、大小写、颜色码）属在线服务职责，这里只提示
                if re.sub(r"\s+", "", group) != re.sub(r"\s+", "", raw_plate):
                    warn(
                        "P002",
                        f"plateGroupKey={group!r} 与 payload.{plate_col}={raw_plate!r} 不同，确认规范化规则",
                    )

        return issues


def validate_stream(lines: Iterable[str], strict_hash: bool = True) -> tuple[list[Issue], int]:
    validator = Validator(strict_hash=strict_hash)
    issues: list[Issue] = []
    count = 0
    for lineno, raw in enumerate(lines, start=1):
        raw = raw.strip()
        if not raw or raw.startswith("//"):
            continue
        count += 1
        try:
            event = json.loads(raw)
        except json.JSONDecodeError as exc:
            issues.append(Issue(lineno, "S000", "error", f"JSON 解析失败: {exc}"))
            continue
        issues.extend(validator.validate(event, lineno))
    return issues, count


def selftest() -> int:
    """用生成的 golden 样本自检：样本必须全部通过。"""
    examples = sorted((CONTRACTS / "examples").glob("*.json"))
    if not examples:
        print("未找到 golden 样本，先运行 gen_contracts.py", file=sys.stderr)
        return 2
    lines = [p.read_text(encoding="utf-8") for p in examples]
    issues, count = validate_stream(lines)
    errors = [i for i in issues if i.level == "error"]
    warns = [i for i in issues if i.level == "warn"]
    print(f"golden 样本自检: {count} 个, errors={len(errors)}, warnings={len(warns)}")
    for i in issues:
        print(f"  {examples[i.line - 1].name}  {i.render()}")
    return 0 if not errors else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="事件契约与业务规则校验")
    parser.add_argument("path", nargs="?", help="NDJSON 文件，- 表示 stdin")
    parser.add_argument("--json", action="store_true", help="输出 JSON 报告")
    parser.add_argument("--selftest", action="store_true", help="校验 golden 样本")
    parser.add_argument(
        "--lenient-hash",
        action="store_true",
        help="payloadHash 不一致降级为告警（仅用于排查历史数据）",
    )
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()

    if not args.path:
        parser.error("需要 NDJSON 路径或 --selftest")

    if args.path == "-":
        issues, count = validate_stream(sys.stdin, strict_hash=not args.lenient_hash)
    else:
        path = Path(args.path)
        if not path.exists():
            print(f"文件不存在: {path}", file=sys.stderr)
            return 2
        issues, count = validate_stream(
            path.read_text(encoding="utf-8").splitlines(),
            strict_hash=not args.lenient_hash,
        )

    errors = [i for i in issues if i.level == "error"]
    warns = [i for i in issues if i.level == "warn"]

    if args.json:
        print(
            json.dumps(
                {
                    "ok": not errors,
                    "events": count,
                    "errors": len(errors),
                    "warnings": len(warns),
                    "issues": [i.__dict__ for i in issues],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        for i in issues:
            print(i.render())
        print(f"\n事件 {count} 条, errors={len(errors)}, warnings={len(warns)}")
        print("结果: " + ("PASS" if not errors else "FAIL"))
    return 0 if not errors else 1


if __name__ == "__main__":
    sys.exit(main())
