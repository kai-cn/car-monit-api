#!/usr/bin/env python3
"""仓库凭据扫描（T-06）：把"提交了真 token"变成 CI 红灯，而不是等它出现在公开仓库。

为什么自己写而不用 gitleaks
--------------------------
1. 这个仓库的 CI 已经有一堆 Python 门禁，多一个二进制下载就多一个供应链面；
2. 需要按本仓库的形态做白名单：文档里有大量 `sha256:<hex>`、`${ENV:default}`、
   `'t' * 40` 这类**看起来像密钥**的测试常量，通用工具会把它们全报出来，
   最后大家只会习惯性 `# noqa`，门禁形同虚设；
3. 需要"故意改坏必须红"的自证：`--selftest` 内置正负样本，CI 里跑一遍就能证明
   扫描器没有退化成永远返回 0。

规则分级
--------
- `error`：真凭据形态（云厂商 key、私钥块、JWT、连接串带密码、高熵赋值）。
  命中即 exit 1，阻断合并。
- `warn`：弱默认值（`password: "postgres"`）与占位符残留。默认只报告，
  `--strict` 时才阻断——它们不是泄露，但上线前应替换。

误报处理
--------
不提供行内 `# noqa`（会被复制到真凭据旁边）。唯一通道是
`--update-baseline`：把已人工确认的发现按"路径 + 规则 + 值指纹"写入
`docs/security/secret-scan-baseline.json`。指纹含路径与值，文件挪位置或值变了
都会重新报——避免"基线一加，整类规则永久失效"。

用法
----
    python3 docs/security/secret_scan.py --selftest
    python3 docs/security/secret_scan.py .
    python3 docs/security/secret_scan.py . --json
    python3 docs/security/secret_scan.py . --update-baseline   # 需人工 review
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Iterator, Sequence

BASELINE_PATH = Path(__file__).resolve().parent / "secret-scan-baseline.json"

#: 扫描时跳过的目录：构建产物、依赖、VCS 元数据。
SKIP_DIRS = {
    ".git", ".hg", ".svn", "target", "build", "dist", "node_modules",
    "__pycache__", ".venv", "venv", ".mypy_cache", ".pytest_cache",
    ".idea", ".gradle", "out", "coverage", ".next",
}

#: 跳过的二进制/归档扩展名。
SKIP_SUFFIXES = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf", ".zip", ".gz",
    ".tar", ".jar", ".war", ".class", ".so", ".dylib", ".dll", ".exe", ".bin",
    ".parquet", ".avro", ".orc", ".db", ".sqlite", ".woff", ".woff2", ".ttf",
    ".mp4", ".mov", ".mp3", ".docx", ".xlsx", ".pptx",
}

#: 超过这个大小的文件不扫（避免把数据文件当代码读）。
MAX_BYTES = 2 * 1024 * 1024

#: 明显的占位符，出现即不报。
PLACEHOLDER = re.compile(
    r"(?i)(\$\{[^}]*\}|<[^>]*>|x{3,}|\*{3,}|\.{3,}|changeme|change-me|replace[-_ ]?with|"
    r"your[-_ ]|example|placeholder|redacted|dummy|fake|sample|todo|fixme|"
    r"^\s*$|^null$|^none$|^true$|^false$|^0$)"
)

#: 弱默认口令：报告但不阻断（本地开发常见，生产必须替换）。
WEAK_DEFAULTS = {
    "postgres", "root", "admin", "password", "123456", "12345678", "test",
    "guest", "mysql", "redis", "minioadmin", "changeme", "secret",
}


@dataclass(frozen=True)
class Rule:
    code: str
    severity: str
    pattern: re.Pattern[str]
    description: str
    #: 命中后取哪个分组作为"密钥值"（默认 0=整段）
    group: int = 0


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    code: str
    severity: str
    value: str
    context: str

    @property
    def fingerprint(self) -> str:
        material = f"{self.path}|{self.code}|{self.value}".encode("utf-8")
        return hashlib.sha256(material).hexdigest()[:16]

    def masked(self) -> str:
        text = self.value
        if len(text) <= 8:
            return text[:2] + "***"
        return text[:4] + "…" + text[-4:]


RULES: tuple[Rule, ...] = (
    Rule("AWS_ACCESS_KEY", "error", re.compile(r"\b(AKIA[0-9A-Z]{16})\b"),
         "AWS Access Key ID"),
    Rule("AWS_SECRET", "error",
         re.compile(r"(?i)aws[_-]?secret[_-]?access[_-]?key\s*[:=]\s*[\"']?([A-Za-z0-9/+=]{40})"),
         "AWS Secret Access Key", 1),
    Rule("GITHUB_TOKEN", "error",
         re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})\b"),
         "GitHub token"),
    Rule("PRIVATE_KEY", "error",
         re.compile(r"(-----BEGIN (?:RSA |EC |OPENSSH |DSA |PGP )?PRIVATE KEY-----)"),
         "私钥块"),
    Rule("JWT", "error",
         re.compile(r"\b(eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})\b"),
         "JWT（可能是可用的 bearer token）"),
    Rule("SLACK_TOKEN", "error", re.compile(r"\b(xox[baprs]-[A-Za-z0-9-]{10,})\b"), "Slack token"),
    Rule("GOOGLE_API_KEY", "error", re.compile(r"\b(AIza[0-9A-Za-z_-]{35})\b"), "Google API key"),
    Rule("CONN_STRING", "error",
         re.compile(
             r"\b((?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis|amqp)://"
             r"([^:/\s@]{1,64}):([^:\s]{1,64})@([A-Za-z0-9.\-]{1,253})(?::\d{1,5})?/[^\s\"'，。；]*)"
         ),
         "连接串内嵌口令", 1),
    Rule("GENERIC_SECRET", "error",
         re.compile(
             r"(?i)(?:^|[\s{,;(])(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|"
             r"hmac[_-]?key|private[_-]?key)\s*[:=]\s*[\"']([^\"'\s]{12,128})[\"']"
         ),
         "高熵口令/密钥赋值", 1),
)


def shannon_entropy(text: str) -> float:
    """香农熵，用来把"看起来像密钥"和"真的是随机串"分开。"""

    if not text:
        return 0.0
    counts: dict[str, int] = {}
    for char in text:
        counts[char] = counts.get(char, 0) + 1
    total = len(text)
    return -sum((n / total) * math.log2(n / total) for n in counts.values())


def is_placeholder(value: str) -> bool:
    """占位符与模板变量不算凭据。"""

    if PLACEHOLDER.search(value):
        return True
    # 单一字符重复（如 't'*40 的测试 token）不是真凭据
    if len(set(value)) <= 2:
        return True
    # 纯变量引用：${...} / {{ ... }} / ${{ ... }}
    if value.startswith("$") or value.startswith("{{"):
        return True
    return False


def looks_like_secret(value: str) -> bool:
    """高熵判定：长度 ≥12、熵 ≥3.0、至少包含字母与数字/符号中的两类。"""

    if len(value) < 12 or is_placeholder(value):
        return False
    if shannon_entropy(value) < 3.0:
        return False
    classes = sum(
        1
        for predicate in (
            lambda c: c.islower(),
            lambda c: c.isupper(),
            lambda c: c.isdigit(),
            lambda c: not c.isalnum(),
        )
        if any(predicate(c) for c in value)
    )
    return classes >= 2


def _real_dsn_password(match: re.Match[str]) -> bool:
    """连接串里的口令是否为"真口令"：排除模板变量、中文、弱默认值与占位符。"""

    try:
        password = match.group(3)
    except IndexError:
        return False
    if not password or is_placeholder(password):
        return False
    if any(ord(char) > 127 for char in password):
        return False
    # 代码表达式（`"+url.QueryEscape(secret)+"`）不是口令：URL userinfo 里不会出现
    # 引号或括号，出现说明这是拼接代码，不是字面量。
    if any(char in password for char in '"\'()'):
        return False
    if password.lower() in WEAK_DEFAULTS:
        return False
    return shannon_entropy(password) >= 2.0


def iter_files(root: Path) -> Iterator[Path]:
    """遍历待扫文件，跳过构建产物、二进制与大文件。"""

    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.suffix.lower() in SKIP_SUFFIXES:
                continue
            # 扫描器自身含正负样本，扫自己必然全红；用文件名精确排除，不做目录级放行
            if path.name == "secret_scan.py":
                continue
            try:
                if path.stat().st_size > MAX_BYTES:
                    continue
            except OSError:
                continue
            yield path


def scan_line(path: str, lineno: int, line: str) -> list[Finding]:
    """扫一行，返回命中（已过滤占位符与低熵值）。"""

    findings: list[Finding] = []
    for rule in RULES:
        for match in rule.pattern.finditer(line):
            value = match.group(rule.group)
            if rule.code == "CONN_STRING" and not _real_dsn_password(match):
                continue
            if rule.code == "GENERIC_SECRET" and not looks_like_secret(value):
                continue
            # 结构化规则（AKIA/ghp_/私钥/JWT）不做占位符过滤：形状对就该有人看一眼，
            # 官方文档里的 AKIAIOSFODNN7EXAMPLE 也要靠基线豁免，而不是靠"含 EXAMPLE"放过——
            # 否则真 key 只要文件名带 example 就能溜过去。
            findings.append(
                Finding(path, lineno, rule.code, rule.severity, value, line.strip()[:160])
            )
            break  # 同一行同一规则只报一次

    # 弱默认口令单独判定：不阻断，但要求上线前替换
    weak = re.search(
        r"(?i)(?:password|passwd|pwd)\s*[:=]\s*[\"']([^\"'\s]{3,})[\"']", line
    )
    if weak and weak.group(1).lower() in WEAK_DEFAULTS:
        findings.append(
            Finding(path, lineno, "WEAK_DEFAULT", "warn", weak.group(1), line.strip()[:160])
        )
    return findings


def scan_paths(paths: Iterable[Path]) -> list[Finding]:
    """扫描文件或目录列表。"""

    findings: list[Finding] = []
    for target in paths:
        if target.is_file():
            files: Sequence[Path] = [target]
        else:
            files = list(iter_files(target))
        for path in files:
            try:
                text = path.read_text(encoding="utf-8", errors="strict")
            except (UnicodeDecodeError, OSError):
                continue  # 二进制或不可读，跳过
            try:
                relative = str(path.resolve().relative_to(Path.cwd().resolve()))
            except ValueError:
                relative = str(path)
            for lineno, line in enumerate(text.splitlines(), start=1):
                findings.extend(scan_line(relative, lineno, line))
    return findings


def load_baseline(path: Path = BASELINE_PATH) -> set[str]:
    if not path.exists():
        return set()
    data = json.loads(path.read_text(encoding="utf-8"))
    return set(data.get("fingerprints", []))


def write_baseline(findings: Iterable[Finding], path: Path = BASELINE_PATH) -> None:
    entries = sorted({f.fingerprint for f in findings})
    payload = {
        "说明": "已人工确认的误报指纹（路径+规则+值）。新增条目必须 review，禁止批量刷新。",
        "fingerprints": entries,
    }
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


SELFTEST_POSITIVE = [
    ("config.py", 'aws_key = "AKIAIOSFODNN7EXAMPLE"'),
    ("config.yml", 'github_token: "ghp_1234567890abcdefghijklmnopqrstuvwxyz"'),
    ("key.pem", "-----BEGIN RSA PRIVATE KEY-----"),
    ("app.yml", 'jwt: "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"'),
    ("db.yml", 'url: "postgresql://app:S3cr3tP@ssw0rd@db.internal:5432/prod"'),
    ("settings.py", 'api_key = "Zx9Qw3Er7Ty1Ui5Op2As4Df6Gh8Jk0Lm"'),
]

SELFTEST_NEGATIVE = [
    ("conftest.py", 'token = "t" * 40'),
    ("docs.md", "payloadHash: sha256:8b7e49d4f1ebb331660089cfc87009cee4df0b94c2cbe249e6b9411c4f436190"),
    ("app.yml", 'password: "${DB_PASSWORD}"'),
    ("secret.example.yaml", 'password: "<REPLACE-WITH-REAL-SECRET>"'),
    ("app.yml", 'url: "postgresql://user:${DB_PASS}@host/db"'),
    ("code.py", 'secret = "changeme"'),
    ("docs.md", "示例：AKIAIOSFODNN7EXAMPLE 是 AWS 官方文档里的假 key"),
]


def selftest() -> int:
    """自证：正样本必须命中，负样本必须不命中。"""

    failures = 0
    for path, line in SELFTEST_POSITIVE:
        hits = scan_line(path, 1, line)
        errors = [h for h in hits if h.severity == "error"]
        if not errors:
            failures += 1
            print(f"  FAIL 正样本未命中: {line}")
    for path, line in SELFTEST_NEGATIVE:
        hits = [h for h in scan_line(path, 1, line) if h.severity == "error"]
        # 文档行里引用了假 key，仍应被 AKIA 规则命中——这类"示例"必须进基线，
        # 不能靠规则放过，否则真 key 也会被同一句话放过。
        if path == "docs.md" and "AKIA" in line:
            if not hits:
                failures += 1
                print(f"  FAIL 文档中的 key 形态也必须命中（由基线豁免）: {line}")
            continue
        if hits:
            failures += 1
            print(f"  FAIL 负样本被误报: {line} -> {[h.code for h in hits]}")
    total = len(SELFTEST_POSITIVE) + len(SELFTEST_NEGATIVE)
    print(f"自检: {total - failures}/{total} 通过")
    return 1 if failures else 0


def render(findings: Sequence[Finding]) -> None:
    if not findings:
        print("未发现凭据。")
        return
    print(f"{'级别':4s} {'规则':14s} {'位置':48s} 值")
    for item in sorted(findings, key=lambda f: (f.severity != "error", f.path, f.line)):
        location = f"{item.path}:{item.line}"
        print(f"{item.severity:4s} {item.code:14s} {location:48s} {item.masked()}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="仓库凭据扫描")
    parser.add_argument("paths", nargs="*", default=["."], help="待扫路径，默认当前目录")
    parser.add_argument("--selftest", action="store_true", help="跑内置正负样本自检")
    parser.add_argument("--json", action="store_true", help="输出 JSON 报告")
    parser.add_argument("--strict", action="store_true", help="弱默认口令也阻断")
    parser.add_argument("--update-baseline", action="store_true", help="把当前发现写入基线（需人工 review）")
    parser.add_argument("--baseline", type=Path, default=BASELINE_PATH, help="基线文件路径")
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()

    targets = [Path(p) for p in (args.paths or ["."])]
    findings = scan_paths(targets)

    if args.update_baseline:
        # 只登记 error：warn（弱默认口令）必须一直可见，否则"上线前替换"的提醒会被基线吃掉
        reviewed = [f for f in findings if f.severity == "error"]
        write_baseline(reviewed, args.baseline)
        print(f"已写入基线 {args.baseline}（{len(reviewed)} 条），请 review 后再提交。")
        return 0

    baseline = load_baseline(args.baseline)
    known = [f for f in findings if f.fingerprint in baseline]
    fresh = [f for f in findings if f.fingerprint not in baseline]
    blocking = [f for f in fresh if f.severity == "error" or (args.strict and f.severity == "warn")]

    if args.json:
        print(json.dumps(
            {
                "ok": not blocking,
                "total": len(findings),
                "baselined": len(known),
                "blocking": len(blocking),
                "findings": [
                    {
                        "path": f.path, "line": f.line, "code": f.code,
                        "severity": f.severity, "masked": f.masked(),
                        "fingerprint": f.fingerprint,
                    }
                    for f in findings
                ],
            },
            ensure_ascii=False,
            indent=2,
        ))
    else:
        render(fresh)
        if known:
            print(f"\n基线豁免 {len(known)} 条（已人工确认）。")
        print(f"\n结论: {'FAIL' if blocking else 'PASS'}  阻断 {len(blocking)} 条，新增 {len(fresh)} 条")
    return 1 if blocking else 0


if __name__ == "__main__":
    sys.exit(main())
