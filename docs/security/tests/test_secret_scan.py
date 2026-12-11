"""凭据扫描器的单元测试（T-06）。

重点不是"扫描器能跑"，而是**它在该红的时候真的红**：
- 正样本（各类真凭据形态）必须命中；
- 负样本（占位符、模板变量、测试常量、哈希）必须不命中；
- 基线只豁免登记过的"路径+规则+值"，换值必须重新报；
- 整个仓库当前必须是 PASS（否则 CI 会红，说明基线没跟上或真有问题）。
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

SECURITY_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = SECURITY_DIR.parents[1]
sys.path.insert(0, str(SECURITY_DIR))

import secret_scan as scan  # noqa: E402

POSITIVE = [
    ("config.py", 'aws_key = "AKIAZ7XK2MNPQ4RTVWXY"', "AWS_ACCESS_KEY"),
    ("config.yml", 'token: "ghp_abcdefghijklmnopqrstuvwxyz0123456789"', "GITHUB_TOKEN"),
    ("key.pem", "-----BEGIN RSA PRIVATE KEY-----", "PRIVATE_KEY"),
    ("db.yml", 'url: "postgresql://app:S3cr3tP4ssw0rd@db.internal:5432/prod"', "CONN_STRING"),
    ("settings.py", 'api_key = "Zx9Qw3Er7Ty1Ui5Op2As4Df6Gh8Jk0Lm"', "GENERIC_SECRET"),
]

NEGATIVE = [
    ("conftest.py", 'token = "t" * 40'),
    ("docs.md", "payloadHash: sha256:8b7e49d4f1ebb331660089cfc87009cee4df0b94c2cbe249e6b9411c4f436190"),
    ("app.yml", 'password: "${DB_PASSWORD}"'),
    ("secret.example.yaml", 'password: "<REPLACE-WITH-REAL-SECRET>"'),
    ("app.yml", 'url: "postgresql://user:${DB_PASS}@host/db"'),
    ("code.py", 'secret = "changeme"'),
    ("redact_test.go", 'RedactString("postgres://u:"+url.QueryEscape(secret)+"@host/db")'),
]


@pytest.mark.parametrize("path,line,code", POSITIVE)
def test_positive_samples_are_detected(path: str, line: str, code: str) -> None:
    hits = scan.scan_line(path, 1, line)
    assert any(h.code == code and h.severity == "error" for h in hits), (
        f"未命中 {code}: {line} -> {[h.code for h in hits]}"
    )


@pytest.mark.parametrize("path,line", NEGATIVE)
def test_negative_samples_are_not_reported(path: str, line: str) -> None:
    hits = [h for h in scan.scan_line(path, 1, line) if h.severity == "error"]
    assert not hits, f"误报: {line} -> {[h.code for h in hits]}"


def test_weak_default_is_warn_not_error() -> None:
    hits = scan.scan_line("app.yml", 1, 'password: "postgres"')
    codes = {h.code: h.severity for h in hits}
    assert codes.get("WEAK_DEFAULT") == "warn"
    assert all(severity != "error" for severity in codes.values())


def test_baseline_roundtrip(tmp_path: Path) -> None:
    finding = scan.Finding("a.py", 1, "GENERIC_SECRET", "error", "Zx9Qw3Er7Ty1Ui5Op2As4Df6Gh8Jk0Lm", "")
    baseline = tmp_path / "baseline.json"
    scan.write_baseline([finding], baseline)

    data = json.loads(baseline.read_text(encoding="utf-8"))
    assert data["fingerprints"] == [finding.fingerprint]
    assert scan.load_baseline(baseline) == {finding.fingerprint}


def test_baseline_is_value_specific(tmp_path: Path) -> None:
    """同一路径同一规则、换了值，旧基线不能豁免——否则轮换后的真口令会被静音。"""

    first = scan.Finding("a.py", 1, "GENERIC_SECRET", "error", "Zx9Qw3Er7Ty1Ui5Op2As4Df6Gh8Jk0Lm", "")
    second = scan.Finding("a.py", 1, "GENERIC_SECRET", "error", "Qq1Ww2Ee3Rr4Tt5Yy6Uu7Ii8Oo9Pp0Aa", "")
    baseline = tmp_path / "baseline.json"
    scan.write_baseline([first], baseline)
    known = scan.load_baseline(baseline)
    assert first.fingerprint in known
    assert second.fingerprint not in known


def test_fake_token_in_temp_dir_fails(tmp_path: Path) -> None:
    """端到端负向：临时目录放一个假 key，CLI 必须 exit 1。"""

    leak = tmp_path / "leak.py"
    leak.write_text('aws_access_key_id = "AKIAZ7XK2MNPQ4RTVWXY"\n', encoding="utf-8")
    completed = subprocess.run(
        [sys.executable, str(SECURITY_DIR / "secret_scan.py"), str(tmp_path)],
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert completed.returncode == 1, completed.stdout + completed.stderr
    assert "AWS_ACCESS_KEY" in completed.stdout


def test_repository_is_clean() -> None:
    """仓库当前必须 PASS：基线覆盖已 review 的夹具，真凭据为 0。"""

    completed = subprocess.run(
        [sys.executable, str(SECURITY_DIR / "secret_scan.py"), str(REPO_ROOT)],
        capture_output=True,
        text=True,
        timeout=300,
    )
    assert completed.returncode == 0, completed.stdout[-3000:] + completed.stderr[-1000:]
    assert "PASS" in completed.stdout


def test_selftest_passes() -> None:
    completed = subprocess.run(
        [sys.executable, str(SECURITY_DIR / "secret_scan.py"), "--selftest"],
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert completed.returncode == 0, completed.stdout
