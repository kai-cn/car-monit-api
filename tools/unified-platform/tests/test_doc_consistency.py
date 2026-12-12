"""文档口径一致性门禁（含反证）。

这里只守两件已经被真实踩过的事：
台账条数与 README 声明不一致、版本头取不到。两条都必须能在故意改坏时变红。
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import doc_consistency  # noqa: E402

REPO = Path(__file__).resolve().parents[3]


def test_docs_are_consistent() -> None:
    assert doc_consistency.diff() == []


def test_ledger_counts_match_reality() -> None:
    total, levels = doc_consistency.ledger_counts()
    assert total == 65
    assert (levels["P0"], levels["P1"], levels["P2"]) == (17, 35, 13)


def test_readme_claim_is_parseable() -> None:
    claim = doc_consistency.readme_claim()
    assert claim is not None, "README 里取不到 v1.2 条数声明，格式被改坏了"
    assert claim[0] == 65


def test_wrong_total_is_detected(tmp_path: Path) -> None:
    """把 README 的数字改回 68 → 解析结果必须与台账实际值不符。"""
    readme = tmp_path / "00-README.md"
    text = doc_consistency.README.read_text(encoding="utf-8")
    text = text.replace("65 条缺陷（P0×17/P1×35/P2×13）", "68 条缺陷（P0×17/P1×34/P2×16）")
    readme.write_text(text, encoding="utf-8")

    total, levels = doc_consistency.ledger_counts()
    claim = doc_consistency.readme_claim(readme)
    assert claim is not None
    claimed_total, claimed_levels = claim
    assert total == 65 and claimed_total == 68
    assert levels["P2"] == 13 and claimed_levels["P2"] == 16


def test_missing_version_header_is_detected(tmp_path: Path) -> None:
    """抽掉一篇文档的版本行 → 必须报。"""
    doc = tmp_path / "99-样例.md"
    doc.write_text("# 标题\n\n正文，没有版本行。\n", encoding="utf-8")

    headers = doc_consistency.version_headers(tmp_path)
    assert headers["99-样例.md"] == []


def test_two_version_headers_are_detected(tmp_path: Path) -> None:
    """同一篇出现两个版本号最误导，必须报。"""
    doc = tmp_path / "99-样例.md"
    doc.write_text(
        "# 标题\n\n- 版本：v1.4（2026-12-12）\n- 版本：v1.2（2026-12-11）\n",
        encoding="utf-8")

    headers = doc_consistency.version_headers(tmp_path)
    assert len(headers["99-样例.md"]) == 2


def test_cli_exit_codes(tmp_path: Path) -> None:
    ok = subprocess.run([sys.executable, str(doc_consistency.__file__)],
                        capture_output=True, text=True, cwd=str(REPO))
    assert ok.returncode == 0, ok.stderr
    assert "文档口径一致" in ok.stdout

    absent = subprocess.run([sys.executable, str(doc_consistency.__file__),
                             "--ledger", str(tmp_path / "nope.md")],
                            capture_output=True, text=True, cwd=str(REPO))
    assert absent.returncode == 2
