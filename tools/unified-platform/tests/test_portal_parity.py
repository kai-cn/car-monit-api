"""Portal 契约对拍门禁（含反证）。

只测"能跑通"等于没测：对拍工具最常见的失败模式是**永远返回 0**
（正则没匹配上、路径写错、异常被吞）。所以这里每条正向断言都配一条反证：
故意改坏输入，工具必须报出那一项。
"""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import portal_parity  # noqa: E402

REPO = Path(__file__).resolve().parents[3]


def test_contract_matches_implementation() -> None:
    assert portal_parity.diff() == [], "Portal 端点/错误码与 OpenAPI 不一致"


def test_openapi_paths_are_the_ten_portal_endpoints() -> None:
    spec = portal_parity.openapi_endpoints()
    assert len(spec) == 10
    assert all(path.startswith("/api/v1/portal/") for path in spec)
    assert all(methods == {"post"} for methods in spec.values())


def test_missing_implementation_is_detected(tmp_path: Path) -> None:
    """删掉枚举里的一条 → 工具必须报"OpenAPI 有、实现没有"。"""
    enum = tmp_path / "PortalEndpoint.java"
    text = portal_parity.ENDPOINT_ENUM.read_text(encoding="utf-8")
    text = text.replace(
        '    VEHICLE_TRAJECTORY("/api/v1/portal/vehicles/trajectory", "vehicles.trajectory",\n'
        '            PortalQueryValidator.Kind.TRAJECTORY);',
        '    VEHICLE_TRAJECTORY("/api/v1/portal/vehicles/trajectory-x", "vehicles.trajectory",\n'
        '            PortalQueryValidator.Kind.TRAJECTORY);',
    )
    enum.write_text(text, encoding="utf-8")

    problems = portal_parity.diff(enum_path=enum)
    assert any("OpenAPI 有、实现没有" in p and "vehicles/trajectory" in p for p in problems)
    assert any("实现有、OpenAPI 没有" in p for p in problems)


def test_extra_endpoint_in_openapi_is_detected(tmp_path: Path) -> None:
    """OpenAPI 多加一条 → 工具必须报出来（文档先行也要有人实现）。"""
    spec = tmp_path / "F.yaml"
    text = portal_parity.OPENAPI.read_text(encoding="utf-8")
    text = text.replace(
        "  /api/v1/portal/events/search:\n",
        "  /api/v1/portal/metrics/extra/new:\n    post:\n      responses:\n        '200': { description: OK }\n"
        "  /api/v1/portal/events/search:\n",
    )
    spec.write_text(text, encoding="utf-8")

    problems = portal_parity.diff(openapi_path=spec)
    assert any("metrics/extra/new" in p for p in problems)


def test_missing_error_code_is_detected(tmp_path: Path) -> None:
    """契约多一个错误码 → 工具必须报"没有 Java 实现"。"""
    spec = tmp_path / "F.yaml"
    text = portal_parity.OPENAPI.read_text(encoding="utf-8")
    text = text.replace("UPSTREAM_TIMEOUT, INTERNAL]", "UPSTREAM_TIMEOUT, INTERNAL, QUOTA_EXCEEDED]")
    spec.write_text(text, encoding="utf-8")

    problems = portal_parity.diff(openapi_path=spec)
    assert any("QUOTA_EXCEEDED" in p for p in problems)


def test_java_only_error_code_is_detected(tmp_path: Path) -> None:
    """Java 自造错误码 → 前端解析不了，必须报。"""
    codes = tmp_path / "PortalErrorCode.java"
    text = portal_parity.PORTAL_CODES.read_text(encoding="utf-8")
    text = text.replace("INTERNAL(HttpStatus.INTERNAL_SERVER_ERROR, false);",
                        "INTERNAL(HttpStatus.INTERNAL_SERVER_ERROR, false),\n"
                        "    TOTALLY_NEW_CODE(HttpStatus.I_AM_A_TEAPOT, false);")
    codes.write_text(text, encoding="utf-8")

    problems = portal_parity.diff(portal_codes=codes)
    assert any("TOTALLY_NEW_CODE" in p for p in problems)


def test_cli_exit_codes(tmp_path: Path) -> None:
    ok = subprocess.run([sys.executable, str(portal_parity.__file__)],
                        capture_output=True, text=True, cwd=str(REPO))
    assert ok.returncode == 0, ok.stderr
    assert "对拍通过" in ok.stdout

    # 输入缺失必须是 2（"查不了"），不能是 0（"查过了，没问题"）
    absent = subprocess.run([sys.executable, str(portal_parity.__file__),
                             "--openapi", str(tmp_path / "nope.yaml")],
                            capture_output=True, text=True, cwd=str(REPO))
    assert absent.returncode == 2
    assert "缺少输入文件" in absent.stderr

    # 有差异是 1
    broken = tmp_path / "F.yaml"
    broken.write_text(
        portal_parity.OPENAPI.read_text(encoding="utf-8")
        .replace("  /api/v1/portal/events/search:\n", ""),
        encoding="utf-8")
    drifted = subprocess.run([sys.executable, str(portal_parity.__file__), "--openapi", str(broken)],
                             capture_output=True, text=True, cwd=str(REPO))
    assert drifted.returncode == 1
    assert "对拍失败" in drifted.stderr
