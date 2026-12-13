"""Gold（Iceberg）→ StarRocks 物化：Stream Load 写入器。

为什么需要它
------------
`pro-business-api` 的 Portal 适配器用 MySQL 协议读 ``lh_gold.dws_*``，而 Gold 管线
只把结果 ``table.overwrite`` 进 Iceberg——全仓没有任何 StarRocks 写入点。默认态靠
``UnavailableMetricsSource`` 返回 503 是安全的，但 ``traffic.portal.toll.gold.enabled``
一开就会变成 **200 + 空数组**：接口不报错、页面显示 0，这是最难查的一类假成功。
本模块补的就是这一段。

三个必须做对的地方
------------------
1. **幂等**。StarRocks Stream Load 的 ``label`` 是事务级去重键：同 label 重复提交
   返回 ``Label Already Exists``，数据不会写两遍。所以 label 必须由**内容**决定
   （表 + 业务日 + payload 摘要），不能带时间戳或随机数——否则重跑一次就翻倍。
2. **覆盖语义**。Gold 是"按业务日整日重算"，StarRocks 侧必须是 **PRIMARY KEY**
   模型（按 key upsert），不能是 ``AGGREGATE KEY ... SUM``：SUM 模型下同一窗口重跑
   一次就把指标加一遍，数字翻倍且看不出异常。``ddl_for()`` 因此生成 PRIMARY KEY 表。
   注意这与 ``v1.0/sql/03_starrocks_ddl.sql`` 里的 ``lake.dws_*``（AGGREGATE+SUM）
   并不冲突：那是 Flink 流式 sink 的**增量**表，本模块写的是 ``lh_gold.*``
   的**终值**表，两者同名不同库、语义不同。
3. **不静默丢行**。``max_filter_ratio=0``：只要有一行被过滤（类型不符、超长），
   整批失败。默认的 0.1 会让 0.1% 的行悄悄消失，而 ``NumberLoadedRows`` 看起来
   仍然正常。错误详情通过 ``ErrorURL`` 暴露。

用法
----
    cfg = StarRocksConfig.from_env(os.environ)
    client = StarRocksClient(cfg)
    m = GoldMaterializer(catalog, client, state_dir="/var/lib/lakehouse")
    report = m.materialize(business_date=date(2026, 12, 11), dry_run=True)
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import socket
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.table import Table

from ..logging import get_logger
from . import tables as gt
from .pipeline import overwrite_filter

log = get_logger("lakehouse.gold.starrocks")

#: Stream Load 的 label 上限（StarRocks 文档：128 字节，且只允许 ``[A-Za-z0-9_-]``）。
MAX_LABEL_LEN = 128

#: 这些 Status 表示"这批数据已经在库里了"，重放不是错误。
IDEMPOTENT_STATUS = frozenset({"Label Already Exists", "Publish Timeout"})


class StarRocksError(RuntimeError):
    """Stream Load 失败。消息里带 StarRocks 返回的 Message 与 ErrorURL。"""


# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class StarRocksConfig:
    """连接参数。默认值与 ``03_starrocks_ddl.sql`` 的部署口径一致。"""

    host: str = "127.0.0.1"
    #: FE 的 HTTP 端口（Stream Load 走 HTTP，不是 9030 的 MySQL 协议端口）
    http_port: int = 8030
    database: str = "lh_gold"
    user: str = "root"
    password: str = ""
    #: 单批超时。1 亿行不该走单批，但 5 分钟给足重试余量。
    timeout_s: float = 300.0
    max_retries: int = 3
    retry_backoff_s: float = 2.0
    #: 生产必须 True；只有本地联调才允许 http。
    https: bool = False

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> "StarRocksConfig":
        e = os.environ if env is None else env

        def _s(key: str, default: str = "") -> str:
            return (e.get(key) or default).strip()

        def _i(key: str, default: int) -> int:
            raw = _s(key)
            return int(raw) if raw else default

        def _f(key: str, default: float) -> float:
            raw = _s(key)
            return float(raw) if raw else default

        def _b(key: str, default: bool) -> bool:
            raw = _s(key).lower()
            if not raw:
                return default
            return raw in {"1", "true", "yes", "on"}

        return cls(
            host=_s("LAKEHOUSE_STARROCKS_HOST", "127.0.0.1"),
            http_port=_i("LAKEHOUSE_STARROCKS_HTTP_PORT", 8030),
            database=_s("LAKEHOUSE_STARROCKS_DB", "lh_gold"),
            user=_s("LAKEHOUSE_STARROCKS_USER", "root"),
            password=_s("LAKEHOUSE_STARROCKS_PASSWORD"),
            timeout_s=_f("LAKEHOUSE_STARROCKS_TIMEOUT_S", 300.0),
            max_retries=_i("LAKEHOUSE_STARROCKS_MAX_RETRIES", 3),
            retry_backoff_s=_f("LAKEHOUSE_STARROCKS_RETRY_BACKOFF_S", 2.0),
            https=_b("LAKEHOUSE_STARROCKS_HTTPS", False),
        )

    @property
    def base_url(self) -> str:
        scheme = "https" if self.https else "http"
        return f"{scheme}://{self.host}:{self.http_port}"


# ---------------------------------------------------------------------------
# 结果
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class StreamLoadResult:
    label: str
    status: str
    message: str
    loaded_rows: int
    total_rows: int
    filtered_rows: int
    txn_id: int | None
    http_status: int

    @property
    def ok(self) -> bool:
        return self.status == "Success" or self.status in IDEMPOTENT_STATUS

    @property
    def replay(self) -> bool:
        """True 表示这批数据之前已经成功写入过（label 去重命中）。"""
        return self.status == "Label Already Exists"


# ---------------------------------------------------------------------------
# 客户端
# ---------------------------------------------------------------------------
class StarRocksClient:
    """Stream Load 客户端。

    ``opener`` 可注入，测试用它替换成假 HTTP；生产不传，走 urllib。
    """

    def __init__(
        self,
        cfg: StarRocksConfig,
        *,
        opener: Callable[[urllib.request.Request, float], Any] | None = None,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.cfg = cfg
        self._opener = opener or (lambda req, timeout: urllib.request.urlopen(req, timeout=timeout))
        self._sleep = sleep

    # -- 内部 ----------------------------------------------------------
    def _auth_header(self) -> str:
        raw = f"{self.cfg.user}:{self.cfg.password}".encode("utf-8")
        return "Basic " + base64.b64encode(raw).decode("ascii")

    def _url(self, table: str) -> str:
        return f"{self.cfg.base_url}/api/{self.cfg.database}/{table}/_stream_load"

    def _request(self, table: str, payload: bytes, label: str, columns: Sequence[str] | None) -> urllib.request.Request:
        headers = {
            "Authorization": self._auth_header(),
            "label": label,
            "format": "json",
            # 逐行 JSON（不是一个大数组）：省一次整体 parse，且能边读边导
            "strip_outer_array": "false",
            # 一行都不许被过滤。默认 0.1 会让少量行静默消失。
            "max_filter_ratio": "0",
            "Expect": "100-continue",
            "Content-Type": "application/json; charset=utf-8",
        }
        if columns:
            headers["columns"] = ",".join(columns)
        return urllib.request.Request(
            self._url(table), data=payload, headers=headers, method="PUT"
        )

    def _parse(self, raw: bytes, label: str, http_status: int) -> StreamLoadResult:
        try:
            body = json.loads(raw.decode("utf-8") or "{}")
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise StarRocksError(
                f"Stream Load 返回非 JSON（HTTP {http_status}，label={label}）：{raw[:300]!r}"
            ) from exc
        return StreamLoadResult(
            label=label,
            status=str(body.get("Status") or ""),
            message=str(body.get("Message") or ""),
            loaded_rows=int(body.get("NumberLoadedRows") or 0),
            total_rows=int(body.get("NumberTotalRows") or 0),
            filtered_rows=int(body.get("NumberFilteredRows") or 0),
            txn_id=body.get("TxnId"),
            http_status=http_status,
        )

    # -- 公开 ----------------------------------------------------------
    def stream_load(
        self,
        table: str,
        payload: bytes,
        label: str,
        *,
        columns: Sequence[str] | None = None,
    ) -> StreamLoadResult:
        """提交一批。可重试错误会按 ``max_retries`` 退避重试。

        ``Label Already Exists`` 与 ``Publish Timeout`` 都算成功：
        前者说明这批数据已经进库（label 去重生效），后者说明事务已提交但可见性
        还没刷新——重试会拿到 Label Already Exists，所以直接返回让上层决定是否
        复查可见性，比抛异常更接近事实。
        """

        if len(label) > MAX_LABEL_LEN:
            raise StarRocksError(f"label 超长（{len(label)} > {MAX_LABEL_LEN}）：{label}")

        last_error: Exception | None = None
        for attempt in range(1, self.cfg.max_retries + 1):
            req = self._request(table, payload, label, columns)
            try:
                with self._opener(req, self.cfg.timeout_s) as resp:
                    raw = resp.read()
                    result = self._parse(raw, label, getattr(resp, "status", 200))
            except urllib.error.HTTPError as exc:
                raw = exc.read() if hasattr(exc, "read") else b""
                # 5xx 是服务端抖动，可重试；4xx 是请求本身有问题，重试只会重复失败
                if exc.code >= 500 and attempt < self.cfg.max_retries:
                    last_error = exc
                    log.warning(
                        "starrocks.stream_load.retry",
                        extra={
                            "table": table,
                            "label": label,
                            "attempt": attempt,
                            "http_status": exc.code,
                        },
                    )
                    self._sleep(self.cfg.retry_backoff_s * attempt)
                    continue
                try:
                    parsed = self._parse(raw, label, exc.code)
                    raise StarRocksError(
                        f"Stream Load 失败（HTTP {exc.code}，table={table}，label={label}）："
                        f"{parsed.status} / {parsed.message}"
                    ) from exc
                except StarRocksError:
                    raise
                except Exception:  # noqa: BLE001 - 非 JSON 错误页
                    raise StarRocksError(
                        f"Stream Load 失败（HTTP {exc.code}，table={table}，label={label}）："
                        f"{raw[:300]!r}"
                    ) from exc
            except (urllib.error.URLError, socket.timeout, TimeoutError) as exc:
                if attempt < self.cfg.max_retries:
                    last_error = exc
                    log.warning(
                        "starrocks.stream_load.retry",
                        extra={
                            "table": table,
                            "label": label,
                            "attempt": attempt,
                            "reason": str(exc),
                        },
                    )
                    self._sleep(self.cfg.retry_backoff_s * attempt)
                    continue
                raise StarRocksError(
                    f"Stream Load 连不上 {self.cfg.base_url}（table={table}，label={label}）：{exc}"
                ) from exc

            if result.ok:
                if result.replay:
                    log.info("starrocks.stream_load.replay", extra={"table": table, "label": label})
                return result
            if attempt < self.cfg.max_retries and result.status in {"Publish Timeout"}:
                last_error = StarRocksError(f"{result.status}: {result.message}")
                self._sleep(self.cfg.retry_backoff_s * attempt)
                continue
            raise StarRocksError(
                f"Stream Load 失败（table={table}，label={label}）："
                f"{result.status} / {result.message}"
                + (f"，过滤 {result.filtered_rows} 行" if result.filtered_rows else "")
            )

        raise StarRocksError(f"Stream Load 重试 {self.cfg.max_retries} 次仍失败：{last_error}")


# ---------------------------------------------------------------------------
# DDL
# ---------------------------------------------------------------------------
_SR_TYPES = {
    "TimestampType": "DATETIME(3)",
    "DateType": "DATE",
    "BooleanType": "BOOLEAN",
    "LongType": "BIGINT",
    "DoubleType": "DOUBLE",
}

#: 字符串列宽。维度是编码/ID（≤64），算法版本与质量标记更短，其余给 256。
def _varchar_width(column: gt.GoldColumn) -> int:
    if column.name in {"algorithm_version", "quality_flag"}:
        return 32
    if column.name.endswith("_id") or column.name.endswith("_code"):
        return 64
    if column.name in {"travel_direction", "passage_direction", "incident_type", "device_type"}:
        return 16
    return 256


def starrocks_type(column: gt.GoldColumn) -> str:
    name = type(column.iceberg_type).__name__
    if name == "StringType":
        return f"VARCHAR({_varchar_width(column)})"
    try:
        return _SR_TYPES[name]
    except KeyError:  # pragma: no cover - 新增 Iceberg 类型时必须显式补映射
        raise StarRocksError(f"{column.name}: 未映射的 Iceberg 类型 {name}") from None


def ddl_for(spec: gt.GoldTableSpec, *, database: str = "lh_gold", buckets: int = 8) -> str:
    """生成 ``lh_gold.<table>`` 的建表语句（PRIMARY KEY 模型）。

    Key 取 ``business_date + window_start + 维度``：``business_date`` 必须进 Key
    （StarRocks 要求分区列包含在 Key 里），放首位让分区前缀裁剪生效。
    指标列全部是普通 value 列，重跑即覆盖——这是与 ``lake.dws_*``（AGGREGATE+SUM）
    最本质的区别，见模块 docstring 第 2 条。
    """

    keys = ["business_date", "window_start", *[c.name for c in spec.dims]]
    # 维度去重：dims 里若已含 business_date/window_start（当前没有）不重复列
    seen: set[str] = set()
    key_columns = [k for k in keys if not (k in seen or seen.add(k))]

    lines: list[str] = []
    for column in spec.columns:
        nullable = "" if column.required else " NULL"
        lines.append(
            f"  {column.name:<22s} {starrocks_type(column):<14s}{nullable} COMMENT '{column.comment}'"
        )

    body = ",\n".join(lines)
    hash_key = spec.dims[0].name if spec.dims else "business_date"
    return (
        f"CREATE TABLE IF NOT EXISTS {database}.{spec.name} (\n"
        f"{body}\n"
        f")\n"
        f"PRIMARY KEY ({', '.join(key_columns)})\n"
        f"PARTITION BY RANGE (business_date) ()\n"
        f"DISTRIBUTED BY HASH ({hash_key}) BUCKETS {buckets}\n"
        f"PROPERTIES (\n"
        f'  "replication_num" = "3",\n'
        f'  "compression" = "ZSTD",\n'
        f'  "enable_persistent_index" = "true",\n'
        f'  "dynamic_partition.enable" = "true",\n'
        f'  "dynamic_partition.time_unit" = "DAY",\n'
        f'  "dynamic_partition.start" = "-400",\n'
        f'  "dynamic_partition.end" = "3",\n'
        f'  "dynamic_partition.prefix" = "p",\n'
        f'  "dynamic_partition.buckets" = "{buckets}"\n'
        f");"
    )


# ---------------------------------------------------------------------------
# 行 → JSON
# ---------------------------------------------------------------------------
def _format_value(value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, datetime):
        # StarRocks DATETIME(3) 只认 "YYYY-MM-DD HH:MM:SS[.fff]"，ISO 的 T/Z 会解析失败
        if value.tzinfo is not None:
            value = value.astimezone(timezone.utc).replace(tzinfo=None)
        return value.strftime("%Y-%m-%d %H:%M:%S.") + f"{value.microsecond // 1000:03d}"
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value
    return str(value)


def rows_to_json_lines(spec: gt.GoldTableSpec, rows: Iterable[Mapping[str, Any]]) -> bytes:
    """按 Gold 表列顺序序列化成逐行 JSON。缺列填 null（不跳过，跳过会让 NOT NULL 报错）。"""

    names = [c.name for c in spec.columns]
    out: list[str] = []
    for row in rows:
        obj = {name: _format_value(row.get(name)) for name in names}
        out.append(json.dumps(obj, ensure_ascii=False, separators=(",", ":")))
    return ("\n".join(out) + ("\n" if out else "")).encode("utf-8")


def label_for(table: str, business_date: date, payload: bytes) -> str:
    """内容寻址的 label：同表同日同内容 → 同 label → StarRocks 去重，重跑不翻倍。"""

    digest = hashlib.sha256(payload).hexdigest()[:16]
    return f"gold_{table}_{business_date:%Y%m%d}_{digest}"[:MAX_LABEL_LEN]


# ---------------------------------------------------------------------------
# 物化
# ---------------------------------------------------------------------------
@dataclass
class TablePlan:
    table: str
    business_date: date
    rows: int
    payload_bytes: int
    label: str
    payload: bytes = b""
    skipped: str = ""

    @property
    def empty(self) -> bool:
        return self.rows == 0


@dataclass
class TableResult:
    table: str
    business_date: date
    status: str
    rows: int
    label: str
    message: str = ""
    replay: bool = False

    @property
    def ok(self) -> bool:
        return self.status in {"success", "replay", "skipped-empty", "dry-run"}


@dataclass
class MaterializeReport:
    business_date: date
    dry_run: bool
    results: list[TableResult] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return all(r.ok for r in self.results)

    @property
    def failed(self) -> list[TableResult]:
        return [r for r in self.results if not r.ok]

    def as_dict(self) -> dict[str, Any]:
        return {
            "business_date": self.business_date.isoformat(),
            "dry_run": self.dry_run,
            "ok": self.ok,
            "tables": [
                {
                    "table": r.table,
                    "status": r.status,
                    "rows": r.rows,
                    "label": r.label,
                    "message": r.message,
                    "replay": r.replay,
                }
                for r in self.results
            ],
        }


class GoldMaterializer:
    """把某业务日的 Gold 结果推进 StarRocks。

    ``state_dir`` 下的 ``starrocks-watermark.json`` 记录每张表最后成功物化的业务日
    与 label。它**不是**正确性来源（正确性靠 label 去重），只是让 ``--since``
    这类批量补数不必每次重扫 Iceberg。
    """

    def __init__(
        self,
        catalog: Catalog,
        client: StarRocksClient,
        *,
        state_dir: str | Path = "/tmp/lakehouse",
        database: str | None = None,
    ) -> None:
        self.catalog = catalog
        self.client = client
        self.state_dir = Path(state_dir)
        self.database = database or client.cfg.database

    # -- 水位 ----------------------------------------------------------
    @property
    def watermark_path(self) -> Path:
        return self.state_dir / "starrocks-watermark.json"

    def load_watermark(self) -> dict[str, Any]:
        try:
            return json.loads(self.watermark_path.read_text(encoding="utf-8"))
        except (FileNotFoundError, json.JSONDecodeError):
            return {}

    def _save_watermark(self, table: str, result: TableResult) -> None:
        data = self.load_watermark()
        data[table] = {
            "business_date": result.business_date.isoformat(),
            "label": result.label,
            "rows": result.rows,
            "at": datetime.now(timezone.utc).isoformat(),
        }
        self.state_dir.mkdir(parents=True, exist_ok=True)
        tmp = self.watermark_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(self.watermark_path)

    # -- 计划 ----------------------------------------------------------
    def _load_table(self, name: str) -> Table | None:
        try:
            return self.catalog.load_table(f"{gt.GOLD_NAMESPACE}.{name}")
        except Exception:  # noqa: BLE001 - NoSuchTable / 命名空间缺失都按"没有这张表"处理
            return None

    def plan(
        self,
        business_date: date,
        tables: Sequence[str] | None = None,
        *,
        include_empty: bool = True,
    ) -> list[TablePlan]:
        names = list(tables) if tables else [s.name for s in gt.GOLD_TABLES]
        plans: list[TablePlan] = []
        for name in names:
            spec = gt.table_spec(name)
            table = self._load_table(name)
            if table is None:
                plans.append(
                    TablePlan(name, business_date, 0, 0, "", skipped="Gold 表不存在（先跑 gold run）")
                )
                continue
            arrow = table.scan(row_filter=overwrite_filter(spec, business_date)).to_arrow()
            payload = rows_to_json_lines(spec, arrow.to_pylist())
            plan = TablePlan(
                table=name,
                business_date=business_date,
                rows=arrow.num_rows,
                payload_bytes=len(payload),
                label=label_for(name, business_date, payload),
                payload=payload,
            )
            if plan.empty and not include_empty:
                plan.skipped = "该业务日 0 行"
            plans.append(plan)
        return plans

    # -- 执行 ----------------------------------------------------------
    def materialize(
        self,
        business_date: date,
        tables: Sequence[str] | None = None,
        *,
        dry_run: bool = False,
        force: bool = False,
    ) -> MaterializeReport:
        report = MaterializeReport(business_date=business_date, dry_run=dry_run)
        watermark = {} if force else self.load_watermark()

        for plan in self.plan(business_date, tables):
            if plan.skipped:
                report.results.append(
                    TableResult(plan.table, business_date, "skipped-empty", 0, "", plan.skipped)
                )
                continue

            done = watermark.get(plan.table) or {}
            if (
                not force
                and done.get("business_date") == business_date.isoformat()
                and done.get("label") == plan.label
            ):
                report.results.append(
                    TableResult(
                        plan.table,
                        business_date,
                        "replay",
                        plan.rows,
                        plan.label,
                        "水位显示同 label 已成功，跳过",
                        replay=True,
                    )
                )
                continue

            if dry_run:
                report.results.append(
                    TableResult(
                        plan.table,
                        business_date,
                        "dry-run",
                        plan.rows,
                        plan.label,
                        f"{plan.payload_bytes} B / {plan.rows} 行待写入",
                    )
                )
                continue

            if plan.empty:
                # 空日不写：StarRocks 侧没有"删除某日"的原子原语，
                # 写一个空 batch 只会得到 Success + 0 行，反而掩盖"本该有数"。
                # 真需要清空该日，走 maintenance 里的 DELETE，不在这里猜。
                report.results.append(
                    TableResult(plan.table, business_date, "skipped-empty", 0, plan.label, "0 行，不提交")
                )
                continue

            try:
                loaded = self.client.stream_load(plan.table, plan.payload, plan.label)
            except StarRocksError as exc:
                log.error(
                    "starrocks.materialize.failed",
                    extra={"table": plan.table, "label": plan.label, "error": str(exc)},
                )
                report.results.append(
                    TableResult(plan.table, business_date, "failed", plan.rows, plan.label, str(exc))
                )
                continue

            result = TableResult(
                plan.table,
                business_date,
                "replay" if loaded.replay else "success",
                loaded.loaded_rows or plan.rows,
                plan.label,
                loaded.message,
                replay=loaded.replay,
            )
            report.results.append(result)
            self._save_watermark(plan.table, result)
            log.info(
                "starrocks.materialize.ok",
                extra={
                    "table": plan.table,
                    "rows": result.rows,
                    "label": plan.label,
                    "replay": result.replay,
                },
            )
        return report

    def ddl(self, tables: Sequence[str] | None = None) -> str:
        names = list(tables) if tables else [s.name for s in gt.GOLD_TABLES]
        return "\n\n".join(ddl_for(gt.table_spec(n), database=self.database) for n in names)
