#!/usr/bin/env python3
"""镜像版本一致性门禁：仓库里所有运行入口必须用 `deploy/images.env` 里的 tag。

固化口径：**只固化 tag，不锁 registry**。同一组件只要 tag 与基线一致，registry 前缀
可以是任意国内镜像源（`docker.1ms.run` / `docker.m.daocloud.io` 等），便于源不可用时换源。

为什么需要门禁而不是"约定"
--------------------------
2026-12-13 的盘点发现同一批中间件在仓库里有四套 tag：flink 部署 compose 还是
Flink 1.17.2 / Kafka 3.7 / ES 8.11，湖仓 compose 是 Kafka 3.9 / PG 16，e2e 编排
是 Kafka 3.9.1 / PG 15，CI service container 是 Redis 7 / ES 7.17。约定拦不住这件事
——**改一个 compose 不会让任何测试红**，直到有人在另一台机器上跑不起来。

本脚本做三件事：
1. 解析 `deploy/images.env`（唯一事实源）；
2. 扫活跃运行入口里的镜像引用（compose 的 `image:`、`docker run`、Dockerfile 的 `FROM`）；
3. 报出三类问题：**版本漂移**（组件对、tag 不对）、**未登记镜像**（不在 images.env）、
   **豁免项**（显式登记的原因，不算失败但要打印出来）。

用法::

    python3 tools/unified-platform/image_pins.py           # 报告；有漂移 exit 1
    python3 tools/unified-platform/image_pins.py --json    # 机读

口径边界
--------
* 只扫**活跃入口**（见 SCAN_GLOBS）；`docs/**/evidence/**`、历史实验脚本不扫——
  它们记录的是"当时用什么版本跑的"，改了就是伪造证据。
* 豁免项写在 EXCEPTIONS 里，必须带原因；没有原因的不许进豁免表。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PINS_FILE = ROOT / "deploy" / "images.env"

#: 活跃运行入口。新增部署入口时把 glob 加进来，否则门禁看不见它。
SCAN_GLOBS = (
    "docker-compose.yml",
    "docker-compose.*.yml",
    "docker/docker-compose*.yml",
    "car-monit-flink/deploy/*.yml",
    "car-monit-lakehouse/docker-compose.yml",
    "car-monit-api-*/docker-compose.yml",
    "docs/unified-platform/parallel-dev/scripts/e2e/*.yml",
    "deploy/**/docker-compose*.yml",
    "car-monit-*/Dockerfile",
    ".github/workflows/*.yml",
)

#: 组件识别：镜像仓库名 → 逻辑组件。
#: 顺序有意义（先匹配更具体的），`postgres` 不会误吃 `postgres-exporter`。
COMPONENTS: tuple[tuple[str, str], ...] = (
    ("apecloud/opengauss", "opengauss"),
    ("opengauss/opengauss", "opengauss"),
    ("library/postgres", "postgres"),
    ("postgres", "postgres"),
    ("redis", "redis"),
    ("apache/kafka", "kafka"),
    ("bitnami/kafka", "kafka"),
    ("confluentinc/cp-kafka", "kafka"),
    ("elasticsearch", "elasticsearch"),
    ("library/flink", "flink"),
    ("flink", "flink"),
    # 非基线但被引用的基础设施：不跟随 7 组件基线，但仍要"全仓一个 tag"，
    # 否则同一个 MinIO 在 compose 与压测脚本里可能差出半年。
    ("minio/mc", "minio_mc"),
    ("minio/minio", "minio"),
    ("tabulario/iceberg-rest", "iceberg_rest"),
)

#: 显式豁免：(路径 glob, 组件, 原因)。**没有原因的一律不许加**。
EXCEPTIONS: tuple[tuple[str, str, str], ...] = (
    (
        ".github/workflows/_python.yml",
        "elasticsearch",
        "car-monit-api-python 锁定 elasticsearch-py 7.17（requirements.txt `<8.0`），"
        "7.x 客户端会拒绝 9.x 服务端；升级客户端属独立任务，不在镜像固化范围",
    ),
    (
        ".github/workflows/*parity*.yml",
        "elasticsearch",
        "readonly-parity-cloud 云上回归仍固定 ES 7.17.13 服务端；pro-business-api 客户端已升 9.5.7，"
        "该 workflow 需同步改镜像并复跑回归（独立任务，避免本轮误改 CI 语义）",
    ),
    (
        ".github/workflows/*junit*.yml",
        "elasticsearch",
        "同上：Java 侧已升 9.5.7 客户端，junit workflow 的 ES 7.x 服务端镜像待同步",
    ),
    (
        "scripts/v3/ops/dbupgrade/*.sh",
        "*",
        "数据库版本升级实验脚本：old/new 两侧的版本是被测变量本身，不能统一",
    ),
    (
        "car-monit-flink/scripts/pg19-bench.sh",
        "postgres",
        "PG19 造数实验的复现脚本：镜像版本是被测对象，改了实验不可复现",
    ),
    (
        "car-monit-flink/scripts/pg17-18-columnar-bench.sh",
        "postgres",
        "PG16/17/18 列存 A/B 的复现脚本：版本是自变量",
    ),
)

IMAGE_LINE = re.compile(r"^\s*image:\s*(?P<ref>[^\s#]+)", re.MULTILINE)
FROM_LINE = re.compile(r"^\s*FROM\s+(?P<ref>[^\s]+)", re.MULTILINE)


@dataclass(frozen=True)
class Pin:
    component: str
    ref: str
    tag: str


def tag_of(ref: str) -> str:
    """取镜像引用的 tag（去掉 digest 与 registry 前缀）；无 tag 返回空串。"""

    bare = ref.split("@", 1)[0]
    last = bare.rsplit("/", 1)[-1]
    if ":" not in last:
        return ""
    return last.rsplit(":", 1)[-1]


def matches_pin(ref: str, pin: Pin) -> bool:
    """组件相同且 tag 相同即视为符合固化（registry 前缀允许换源）。"""

    return component_of(ref) == pin.component and tag_of(ref) == pin.tag


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    ref: str
    component: str
    expected: str
    kind: str  # "drift" | "unknown"
    reason: str = ""


def load_pins(path: Path = PINS_FILE) -> dict[str, Pin]:
    pins: dict[str, Pin] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key, value = key.strip(), value.strip()
        if not key.endswith("_IMAGE"):
            continue
        component = key[: -len("_IMAGE")].lower()
        tag = value.rsplit(":", 1)[-1]
        pins[component] = Pin(component=component, ref=value, tag=tag)
    return pins


def component_of(ref: str) -> str | None:
    """把镜像引用归到逻辑组件；未登记返回 None。

    按**路径段**匹配，不做子串匹配：子串会让 `prometheuscommunity/postgres-exporter`
    命中 `postgres`，进而把导出器当成数据库判红/判绿——它根本不是数据库，
    版本跟不跟随基线毫无意义。
    """

    bare = ref.split("@", 1)[0]
    repo = bare.rsplit(":", 1)[0] if ":" in bare.rsplit("/", 1)[-1] else bare
    repo = repo.lower().strip("/")
    segments = repo.split("/")
    for needle, component in COMPONENTS:
        if "/" in needle:
            # 带命名空间的条目要求完整后缀，`library/postgres` 不能命中 `x/library/postgres-x`
            if repo == needle or repo.endswith("/" + needle):
                return component
        elif needle in segments:
            return component
    return None


def _logical_lines(text: str) -> list[tuple[int, str]]:
    """把反斜杠续行拼成逻辑行，并保留起始行号。

    为什么必须拼：`docker run \\` 的参数分散在十几行里，镜像名往往在最后一行，
    按物理行扫会漏掉（实测 `apecloud/opengauss:7.0.0` 就这么漏的）。
    """

    out: list[tuple[int, str]] = []
    buf: list[str] = []
    start = 0
    for number, raw in enumerate(text.splitlines(), start=1):
        if not buf:
            start = number
        if raw.rstrip().endswith("\\"):
            buf.append(raw.rstrip()[:-1])
            continue
        buf.append(raw)
        out.append((start, " ".join(buf)))
        buf = []
    if buf:
        out.append((start, " ".join(buf)))
    return out


def _iter_refs(path: Path) -> list[tuple[int, str]]:
    text = path.read_text(encoding="utf-8", errors="replace")
    out: list[tuple[int, str]] = []
    for pattern in (IMAGE_LINE, FROM_LINE):
        for m in pattern.finditer(text):
            line = text.count("\n", 0, m.start("ref")) + 1
            out.append((line, m.group("ref")))

    # docker run 的镜像名按 token 认，而不是正则"取最后一个参数"：
    # `docker run -d --name pg18 ... postgres:18` 里 `pg18` 会被误当镜像名，
    # 取到它之后正则就不再往后看了（实测漏报 postgres:18）。
    for line, logical in _logical_lines(text):
        if "docker run" not in logical:
            continue
        for token in logical.split():
            token = token.strip("'\"")
            if not token or token.startswith("-") or token.startswith("/") or token.startswith("./"):
                continue
            if ":" not in token and "/" not in token:
                continue
            if component_of(token) is None:
                continue
            out.append((line, token))
    return out


def _exception_for(path: str, component: str) -> str | None:
    from fnmatch import fnmatch

    for pattern, comp, reason in EXCEPTIONS:
        if fnmatch(path, pattern) and (comp == "*" or comp == component):
            return reason
    return None


def scan() -> tuple[list[Finding], list[Finding], list[Finding]]:
    pins = load_pins()
    drift: list[Finding] = []
    unknown: list[Finding] = []
    exempt: list[Finding] = []

    seen: set[Path] = set()
    for pattern in SCAN_GLOBS:
        for path in ROOT.glob(pattern):
            if not path.is_file() or path in seen:
                continue
            seen.add(path)
            rel = str(path.relative_to(ROOT))
            for line, ref in _iter_refs(path):
                component = component_of(ref)
                if component is None:
                    continue
                pin = pins.get(component)
                if pin is None:
                    unknown.append(Finding(rel, line, ref, component, "-", "unknown"))
                    continue
                if matches_pin(ref, pin):
                    continue
                reason = _exception_for(rel, component)
                finding = Finding(rel, line, ref, component, pin.ref, "drift", reason or "")
                (exempt if reason else drift).append(finding)
    return drift, unknown, exempt


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    args = parser.parse_args(argv)

    drift, unknown, exempt = scan()
    pins = load_pins()

    if args.json:
        print(
            json.dumps(
                {
                    "pins": {k: v.ref for k, v in pins.items()},
                    "drift": [d.__dict__ for d in drift],
                    "unknown": [u.__dict__ for u in unknown],
                    "exempt": [e.__dict__ for e in exempt],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 1 if drift or unknown else 0

    print("== 固化基线（deploy/images.env） ==")
    for component, pin in sorted(pins.items()):
        print(f"  {component:14s} {pin.ref}")

    if exempt:
        print()
        print(f"== 豁免 {len(exempt)} 处（有原因，不算失败） ==")
        for e in exempt:
            print(f"  {e.path}:{e.line}  {e.ref}")
            print(f"      原因：{e.reason}")

    if unknown:
        print()
        print(f"== 未登记镜像 {len(unknown)} 处 ==")
        for u in unknown:
            print(f"  {u.path}:{u.line}  {u.ref}  (组件 {u.component})")

    if drift:
        print()
        print(f"== 版本漂移 {len(drift)} 处 ==")
        for d in drift:
            print(f"  {d.path}:{d.line}")
            print(f"      {d.ref}  →  {d.expected}")

    print()
    if drift or unknown:
        print(f"== 镜像固化: FAIL（漂移 {len(drift)} / 未登记 {len(unknown)}） ==")
        return 1
    print("== 镜像固化: PASS（活跃入口与 deploy/images.env 一致） ==")
    return 0


if __name__ == "__main__":
    sys.exit(main())
