"""T-11 两条门禁的回归测试。

门禁本身也要有反证：只在"干净仓库"上跑一遍通过，证明不了它抓得到脏东西。
这里用 tmp_path 造一个假仓库，分别塞进写点和 MySQL 直连，断言必须红。
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


def load_module(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


write_domain = load_module("write_domain_gate", "tools/unified-platform/write_domain.py")
check_no_mysql = load_module("check_no_mysql_gate", "tools/unified-platform/check_no_mysql.py")


def test_canary_matches_so_scanner_is_not_silently_broken():
    assert write_domain.scanner_healthy()
    assert check_no_mysql.canary_ok()


def test_write_domain_ignores_other_namespaces():
    match = write_domain.DWS_WRITE.search("INSERT INTO lh_gold.dws_toll_daily VALUES (1)")
    assert match is not None
    # 带非 jl_data01 的 schema，scan() 会跳过；这里直接验证判定逻辑用的是 schema 分组
    assert match.group("schema") == "lh_gold"


def test_write_domain_flags_rogue_write_point(tmp_path, monkeypatch):
    rogue = tmp_path / "pro-business-api" / "src" / "RogueWriter.java"
    rogue.parent.mkdir(parents=True)
    # SQL 字面量拆成两段拼：门禁扫的是**仓库里真实存在的写点**，
    # 测试夹具不该被自己扫成写点（这正是"字面量扫描"的局限，见 write_domain 文档）。
    sql = "INSERT INTO " + "jl_data01.dws_escape_daily VALUES (1)"
    rogue.write_text('class RogueWriter { void x() { jdbc.update("%s"); } }' % sql,
                     encoding="utf-8")

    monkeypatch.setattr(write_domain, "ROOT", tmp_path)
    monkeypatch.setattr(write_domain, "SELF", tmp_path / "gate.py")
    points, problems = write_domain.audit()

    assert len(points) == 1
    assert any("本仓不允许写" in p for p in problems)


def test_write_domain_passes_on_empty_tree(tmp_path, monkeypatch):
    (tmp_path / "pro-business-api").mkdir()
    monkeypatch.setattr(write_domain, "ROOT", tmp_path)
    monkeypatch.setattr(write_domain, "SELF", tmp_path / "gate.py")

    points, problems = write_domain.audit()
    assert points == []
    assert problems == []


def test_no_mysql_flags_jdbc_url(tmp_path, monkeypatch):
    api = tmp_path / "pro-business-api"
    (api / "src").mkdir(parents=True)
    (api / "src" / "Bad.java").write_text(
        'String url = "jdbc:mysql://127.0.0.1:3307/carmonitdb";', encoding="utf-8")

    monkeypatch.setattr(check_no_mysql, "API", api)
    monkeypatch.setattr(check_no_mysql, "ROOT", tmp_path)
    hits, problems = check_no_mysql.audit()

    assert len(hits) == 1
    assert any("jdbc:mysql" in p or "JDBC URL" in p for p in problems)


def test_no_mysql_flags_driver_dependency(tmp_path, monkeypatch):
    api = tmp_path / "pro-business-api"
    api.mkdir(parents=True)
    (api / "pom.xml").write_text(
        "<dependency><groupId>com.mysql</groupId><artifactId>mysql-connector-j</artifactId></dependency>",
        encoding="utf-8")

    monkeypatch.setattr(check_no_mysql, "API", api)
    monkeypatch.setattr(check_no_mysql, "ROOT", tmp_path)
    hits, problems = check_no_mysql.audit()

    assert hits
    assert any("MySQL 驱动" in p for p in problems)


def test_real_repo_passes_both_gates():
    _, write_problems = write_domain.audit()
    _, mysql_problems = check_no_mysql.audit()
    assert write_problems == []
    assert mysql_problems == []
