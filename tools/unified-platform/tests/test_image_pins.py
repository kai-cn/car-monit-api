"""镜像固化门禁的自测：确保门禁本身不会"永远绿"。

为什么门禁也要测
----------------
`image_pins.py` 是拿正则扫 YAML 的，最容易出的问题是**扫不到**：正则写窄了，
文件里明明写着 `postgres:15` 它却返回 PASS。这种"假绿"比没有门禁更危险。
所以这里用合成文本喂给解析函数，逐个断言"该抓的抓到、不该抓的不抓"。
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "unified-platform"))

import image_pins  # noqa: E402


def test_pins_cover_the_six_pinned_components() -> None:
    pins = image_pins.load_pins()
    assert pins["postgres"].tag == "18.7"
    assert pins["redis"].tag == "8.2"
    assert pins["kafka"].tag == "4.4.0"
    assert pins["elasticsearch"].tag == "9.5.7"
    assert pins["flink"].tag == "2.2.1-java21"
    assert pins["opengauss"].tag == "7.0.0"
    for component, pin in pins.items():
        assert pin.ref.startswith(("docker.1ms.run/", "minio/", "tabulario/")), component


def test_tag_of_and_registry_agnostic_matching() -> None:
    """固化只固化 tag：换国内镜像源（registry 前缀不同）仍应 PASS，tag 不同才 FAIL。"""

    pins = image_pins.load_pins()
    redis_pin = pins["redis"]
    assert image_pins.tag_of("docker.1ms.run/redis:8.2") == "8.2"
    assert image_pins.tag_of("docker.m.daocloud.io/library/redis:8.2") == "8.2"
    assert image_pins.tag_of("redis") == ""
    assert image_pins.matches_pin("docker.m.daocloud.io/library/redis:8.2", redis_pin)
    assert image_pins.matches_pin("docker.xuanyuan.me/redis:8.2", redis_pin)
    assert not image_pins.matches_pin("docker.m.daocloud.io/library/redis:7.4", redis_pin)
    assert not image_pins.matches_pin("docker.m.daocloud.io/library/postgres:8.2", redis_pin)


def test_component_of_does_not_confuse_similar_repos() -> None:
    assert image_pins.component_of("docker.1ms.run/library/postgres:18.7") == "postgres"
    assert image_pins.component_of("postgres:15") == "postgres"
    # 导出器不是数据库，不能被当成 postgres 一起判
    assert image_pins.component_of("prometheuscommunity/postgres-exporter:v0.15") is None
    assert image_pins.component_of("docker.1ms.run/library/elasticsearch:9.5.7") == "elasticsearch"
    assert image_pins.component_of("docker.elastic.co/elasticsearch/elasticsearch:7.17.13") == "elasticsearch"


def _refs(tmp_path: Path, text: str) -> list[tuple[int, str]]:
    p = tmp_path / "f.yml"
    p.write_text(text, encoding="utf-8")
    return image_pins._iter_refs(p)


def test_detects_image_lines(tmp_path: Path) -> None:
    refs = _refs(tmp_path, "services:\n  db:\n    image: postgres:15-alpine\n")
    assert refs == [(3, "postgres:15-alpine")]


def test_detects_docker_run_single_line(tmp_path: Path) -> None:
    """`--name pg18` 里的 pg18 不能被当成镜像名（真踩过）。"""

    refs = _refs(
        tmp_path,
        "docker run -d --name pg18 -e POSTGRES_PASSWORD=x -p 5434:5432 postgres:18\n",
    )
    assert (1, "postgres:18") in refs
    assert all(ref != "pg18" for _, ref in refs)


def test_detects_docker_run_across_continuations(tmp_path: Path) -> None:
    text = (
        "docker run -d --name og \\\n"
        "  -p 5433:5432 \\\n"
        "  docker.1ms.run/apecloud/opengauss:7.0.0\n"
    )
    refs = _refs(tmp_path, text)
    assert (1, "docker.1ms.run/apecloud/opengauss:7.0.0") in refs


def test_ignores_unrelated_tokens(tmp_path: Path) -> None:
    refs = _refs(tmp_path, "docker run --rm alpine:3.19 sh -c 'echo hi'\n")
    assert refs == []


def test_exceptions_always_carry_a_reason() -> None:
    for pattern, component, reason in image_pins.EXCEPTIONS:
        assert reason.strip(), f"{pattern}/{component} 的豁免没有原因"
        assert len(reason) > 10, f"{pattern}/{component} 的原因太短，等于没写"


def test_repository_is_clean() -> None:
    """仓库当前状态必须无漂移；有漂移时失败信息要能直接定位。"""

    drift, unknown, _ = image_pins.scan()
    detail = "\n".join(f"{d.path}:{d.line} {d.ref} → {d.expected}" for d in drift + unknown)
    assert not drift and not unknown, detail


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(pytest.main([__file__, "-q"]))
