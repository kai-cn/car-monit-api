"""StarRocks 物化：DDL 模型、JSON 序列化、label 幂等、重试与失败语义。

用**真 HTTP 服务**（`http.server`）而不是 mock：Stream Load 的正确性有一半在
请求本身（header 名、PUT 方法、label 大小写、body 是逐行 JSON 还是数组），
mock 掉 `urlopen` 就只能验证"我调用了它"，验证不了"StarRocks 会不会认"。
"""

from __future__ import annotations

import json
import threading
from datetime import date, datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Iterator

import pytest

from lakehouse.gold import tables as gt
from lakehouse.gold.pipeline import GoldPipeline
from lakehouse.gold.starrocks import (
    GoldMaterializer,
    StarRocksClient,
    StarRocksConfig,
    StarRocksError,
    ddl_for,
    label_for,
    rows_to_json_lines,
    starrocks_type,
)

from .test_gold_support import DAY, full_rows, gold_catalog  # noqa: F401 - fixture 复用


# ---------------------------------------------------------------------------
# 假 StarRocks FE
# ---------------------------------------------------------------------------
class FakeFE:
    """记录收到的请求，按脚本返回响应。

    ``script`` 里每项是 ``(http_status, body_dict)``；用完后重复最后一项。
    """

    def __init__(self, script: list[tuple[int, dict[str, Any]]] | None = None) -> None:
        self.requests: list[dict[str, Any]] = []
        self.script = script or [(200, {"Status": "Success", "NumberLoadedRows": 1})]
        self._index = 0
        fe = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def do_PUT(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler 约定
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                fe.requests.append(
                    {
                        "path": self.path,
                        "headers": {k.lower(): v for k, v in self.headers.items()},
                        "body": body,
                    }
                )
                status, payload = fe._next()
                raw = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self, *args: Any) -> None:  # 静音
                return

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    def _next(self) -> tuple[int, dict[str, Any]]:
        item = self.script[min(self._index, len(self.script) - 1)]
        self._index += 1
        return item

    def __enter__(self) -> "FakeFE":
        self.thread.start()
        return self

    def __exit__(self, *exc: Any) -> None:
        self.server.shutdown()
        self.server.server_close()


def client_for(fe: FakeFE, **overrides: Any) -> StarRocksClient:
    cfg = StarRocksConfig(
        host="127.0.0.1",
        http_port=fe.port,
        database="lh_gold",
        user="root",
        password="secret",
        max_retries=overrides.pop("max_retries", 3),
        retry_backoff_s=0.0,  # 测试不睡
        **overrides,
    )
    return StarRocksClient(cfg, sleep=lambda _s: None)


@pytest.fixture()
def filled_catalog(gold_catalog):  # noqa: ANN001, ANN201
    """9 张 Gold 表都有 DAY 的数据。"""

    GoldPipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
    return gold_catalog


# ---------------------------------------------------------------------------
# DDL
# ---------------------------------------------------------------------------
class TestDdl:
    def test_primary_key_not_aggregate(self) -> None:
        """必须是 PRIMARY KEY：AGGREGATE+SUM 在重跑时会把指标再加一遍。"""

        sql = ddl_for(gt.table_spec("dws_gantry_traffic_5m"))
        assert "PRIMARY KEY (" in sql
        assert "AGGREGATE KEY" not in sql
        assert " SUM" not in sql
        assert " REPLACE" not in sql

    def test_business_date_in_key_and_partition(self) -> None:
        """StarRocks 硬约束：分区列必须在 Key 里，否则 CREATE TABLE 直接报错。"""

        sql = ddl_for(gt.table_spec("dws_toll_fee_1d"))
        key = sql.split("PRIMARY KEY (", 1)[1].split(")", 1)[0]
        assert key.split(", ")[0] == "business_date"
        assert "PARTITION BY RANGE (business_date)" in sql

    def test_all_gold_tables_generate(self) -> None:
        for spec in gt.GOLD_TABLES:
            sql = ddl_for(spec)
            assert f"lh_gold.{spec.name}" in sql
            # 每个 Gold 列都要出现在 DDL 里，漏一列就是写入时列对不上
            for column in spec.columns:
                assert column.name in sql

    def test_string_width_by_role(self) -> None:
        spec = gt.table_spec("dws_toll_fee_1d")
        by_name = {c.name: c for c in spec.columns}
        assert starrocks_type(by_name["algorithm_version"]) == "VARCHAR(32)"
        assert starrocks_type(by_name["station_id"]) == "VARCHAR(64)"
        assert starrocks_type(by_name["org_code"]) == "VARCHAR(64)"
        assert starrocks_type(by_name["window_start"]) == "DATETIME(3)"
        assert starrocks_type(by_name["business_date"]) == "DATE"
        assert starrocks_type(by_name["fee_fen"]) == "BIGINT"

    def test_nullable_columns_are_null(self) -> None:
        """指标列必须可空：NULL = 算不出来，填 0 会变成"业务归零"。"""

        spec = gt.table_spec("dws_gantry_traffic_5m")
        sql = ddl_for(spec)
        for column in spec.metrics:
            line = next(ln for ln in sql.splitlines() if ln.strip().startswith(column.name))
            assert " NULL" in line, line


# ---------------------------------------------------------------------------
# JSON 序列化
# ---------------------------------------------------------------------------
class TestJson:
    def test_datetime_is_starrocks_format(self) -> None:
        """StarRocks DATETIME 不认 ISO 的 T/Z；带时区的必须先转 UTC 再去掉时区。"""

        spec = gt.table_spec("dws_gantry_traffic_5m")
        row = {
            "window_start": datetime(2026, 12, 10, 16, 0, 0, 123000, tzinfo=timezone.utc),
            "window_end": datetime(2026, 12, 10, 16, 5, 0, tzinfo=timezone.utc),
            "business_date": date(2026, 12, 11),
        }
        line = rows_to_json_lines(spec, [row]).decode().strip()
        obj = json.loads(line)
        assert obj["window_start"] == "2026-12-10 16:00:00.123"
        assert obj["business_date"] == "2026-12-11"
        assert "T" not in obj["window_start"]

    def test_missing_columns_are_null_not_absent(self) -> None:
        """缺列要显式 null：省略 key 会让 NOT NULL 列报错，也可能被当成默认值 0。"""

        spec = gt.table_spec("dws_gantry_traffic_5m")
        obj = json.loads(rows_to_json_lines(spec, [{"business_date": date(2026, 12, 11)}]).decode())
        assert set(obj) == {c.name for c in spec.columns}
        assert obj["capture_cnt"] is None
        assert obj["gantry_id"] is None

    def test_naive_datetime_kept_as_is(self) -> None:
        """Gold 里的 timestamp 是 naive UTC；不能因为"没时区"就当成上海时间加 8 小时。"""

        spec = gt.table_spec("dws_gantry_traffic_5m")
        obj = json.loads(
            rows_to_json_lines(
                spec, [{"window_start": datetime(2026, 12, 10, 16, 0, 0)}]
            ).decode()
        )
        assert obj["window_start"] == "2026-12-10 16:00:00.000"

    def test_empty_rows_is_empty_bytes(self) -> None:
        assert rows_to_json_lines(gt.table_spec("dws_gantry_traffic_5m"), []) == b""


# ---------------------------------------------------------------------------
# label
# ---------------------------------------------------------------------------
class TestLabel:
    def test_content_addressed(self) -> None:
        a = label_for("dws_x", DAY, b'{"a":1}')
        b = label_for("dws_x", DAY, b'{"a":1}')
        c = label_for("dws_x", DAY, b'{"a":2}')
        assert a == b
        assert a != c

    def test_label_charset_and_length(self) -> None:
        label = label_for("dws_gantry_traffic_5m", DAY, b"x" * 10)
        assert len(label) <= 128
        assert all(ch.isalnum() or ch in "_-" for ch in label)
        assert label.startswith("gold_dws_gantry_traffic_5m_20261211_")

    def test_same_day_different_table_differs(self) -> None:
        assert label_for("dws_a", DAY, b"x") != label_for("dws_b", DAY, b"x")


# ---------------------------------------------------------------------------
# Stream Load 客户端
# ---------------------------------------------------------------------------
class TestStreamLoad:
    def test_request_shape(self) -> None:
        with FakeFE() as fe:
            client = client_for(fe)
            result = client.stream_load("dws_a", b'{"a":1}\n', "gold_a_20261211_deadbeef")

        assert result.ok and result.status == "Success"
        req = fe.requests[0]
        assert req["path"] == "/api/lh_gold/dws_a/_stream_load"
        h = req["headers"]
        assert h["label"] == "gold_a_20261211_deadbeef"
        assert h["format"] == "json"
        assert h["strip_outer_array"] == "false"
        # 一行都不许被过滤
        assert h["max_filter_ratio"] == "0"
        assert h["authorization"].startswith("Basic ")
        assert req["body"] == b'{"a":1}\n'

    def test_label_already_exists_is_success(self) -> None:
        """重跑同一个 label 是幂等命中，不是错误——这是"重跑不翻倍"的全部依据。"""

        with FakeFE([(200, {"Status": "Label Already Exists", "Message": "dup"})]) as fe:
            result = client_for(fe).stream_load("dws_a", b"{}\n", "same_label")
        assert result.ok
        assert result.replay
        assert result.status == "Label Already Exists"

    def test_retry_on_5xx_then_success(self) -> None:
        script = [
            (503, {"Status": "Fail", "Message": "be busy"}),
            (200, {"Status": "Success", "NumberLoadedRows": 7}),
        ]
        with FakeFE(script) as fe:
            result = client_for(fe).stream_load("dws_a", b"{}\n", "lbl")
        assert result.ok and result.loaded_rows == 7
        assert len(fe.requests) == 2

    def test_4xx_is_not_retried(self) -> None:
        """4xx 是请求本身有问题，重试只会把同一个错误打三遍。"""

        with FakeFE([(401, {"Status": "Fail", "Message": "auth failed"})]) as fe:
            with pytest.raises(StarRocksError, match="401"):
                client_for(fe).stream_load("dws_a", b"{}\n", "lbl")
        assert len(fe.requests) == 1

    def test_fail_status_raises_with_message(self) -> None:
        with FakeFE([(200, {"Status": "Fail", "Message": "too many filtered rows"})]) as fe:
            with pytest.raises(StarRocksError, match="too many filtered rows"):
                client_for(fe).stream_load("dws_a", b"{}\n", "lbl")

    def test_exhausted_retries_raise(self) -> None:
        with FakeFE([(500, {"Status": "Fail", "Message": "down"})]) as fe:
            with pytest.raises(StarRocksError):
                client_for(fe, max_retries=2).stream_load("dws_a", b"{}\n", "lbl")
        assert len(fe.requests) == 2

    def test_label_too_long_rejected_before_sending(self) -> None:
        with FakeFE() as fe:
            with pytest.raises(StarRocksError, match="label 超长"):
                client_for(fe).stream_load("dws_a", b"{}\n", "x" * 200)
        assert fe.requests == []


# ---------------------------------------------------------------------------
# 物化器
# ---------------------------------------------------------------------------
class TestMaterializer:
    def test_dry_run_sends_nothing(self, filled_catalog, tmp_path) -> None:
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(DAY, dry_run=True)
        assert fe.requests == []
        assert report.ok
        assert all(r.status == "dry-run" for r in report.results)
        assert sum(r.rows for r in report.results) > 0

    def test_end_to_end_writes_all_nine_tables(self, filled_catalog, tmp_path) -> None:
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(DAY)

        assert report.ok, report.as_dict()
        assert len(report.results) == len(gt.GOLD_TABLES)
        # 9 张表都有数据，应该发 9 次；空表不提交
        sent = [r for r in report.results if r.status == "success"]
        assert len(sent) == len(gt.GOLD_TABLES)
        assert len(fe.requests) == len(gt.GOLD_TABLES)

        # 每批 body 都是逐行 JSON，行数与 Gold 表里该日的行数一致
        total = sum(r.rows for r in sent)
        assert total > 0

    def test_second_run_replays_without_http(self, filled_catalog, tmp_path) -> None:
        """水位 + label 双保险：内容没变就不该再打一次 FE。"""

        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            m.materialize(DAY)
            first = len(fe.requests)
            again = m.materialize(DAY)

        assert len(fe.requests) == first  # 没有新增请求
        assert again.ok
        assert all(r.replay for r in again.results)

    def test_force_bypasses_watermark(self, filled_catalog, tmp_path) -> None:
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            m.materialize(DAY)
            before = len(fe.requests)
            m.materialize(DAY, force=True)
        assert len(fe.requests) == before + len(gt.GOLD_TABLES)

    def test_empty_day_is_skipped_not_written(self, filled_catalog, tmp_path) -> None:
        """空日不提交空 batch：Success + 0 行会掩盖"本该有数"。"""

        empty_day = date(2026, 12, 20)
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(empty_day)
        assert fe.requests == []
        assert all(r.status == "skipped-empty" for r in report.results)
        assert report.ok

    def test_failure_does_not_stop_other_tables(self, filled_catalog, tmp_path) -> None:
        """一张表失败不能连坐：其余表照写，报告里 ok=False 让人看得见。"""

        with FakeFE([(200, {"Status": "Fail", "Message": "boom"})]) as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe, max_retries=1), state_dir=tmp_path)
            report = m.materialize(DAY)

        assert not report.ok
        assert len(report.failed) == len(gt.GOLD_TABLES)
        assert all("boom" in r.message for r in report.failed)

    def test_failed_table_has_no_watermark(self, filled_catalog, tmp_path) -> None:
        """失败不能写水位，否则下次重跑会以为已经成功。"""

        with FakeFE([(200, {"Status": "Fail", "Message": "boom"})]) as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe, max_retries=1), state_dir=tmp_path)
            m.materialize(DAY)
        assert m.load_watermark() == {}

    def test_watermark_records_label(self, filled_catalog, tmp_path) -> None:
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(DAY)
        wm = m.load_watermark()
        assert set(wm) == {s.name for s in gt.GOLD_TABLES}
        for result in report.results:
            assert wm[result.table]["label"] == result.label
            assert wm[result.table]["business_date"] == DAY.isoformat()

    def test_missing_gold_table_is_reported(self, gold_catalog, tmp_path) -> None:  # noqa: ANN001
        """表还没建时不能说"成功 0 行"，要明确是 skipped 且带原因。"""

        with FakeFE() as fe:
            m = GoldMaterializer(gold_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(DAY, tables=["dws_gantry_traffic_5m"])
        assert report.results[0].status == "skipped-empty"
        assert "不存在" in report.results[0].message

    def test_only_requested_tables(self, filled_catalog, tmp_path) -> None:
        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            report = m.materialize(DAY, tables=["dws_toll_fee_1d"])
        assert [r.table for r in report.results] == ["dws_toll_fee_1d"]
        assert len(fe.requests) == 1

    def test_payload_rows_match_gold_rows(self, filled_catalog, tmp_path) -> None:
        """提交的 body 行数必须等于 Iceberg 里该业务日的行数，多一行少一行都是 bug。"""

        with FakeFE() as fe:
            m = GoldMaterializer(filled_catalog, client_for(fe), state_dir=tmp_path)
            plans = m.plan(DAY)

        for plan in plans:
            lines = [ln for ln in plan.payload.decode().splitlines() if ln]
            assert len(lines) == plan.rows
            for line in lines:
                assert json.loads(line)["business_date"] == DAY.isoformat()


# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------
class TestConfig:
    def test_from_env_defaults(self) -> None:
        cfg = StarRocksConfig.from_env({})
        assert cfg.http_port == 8030
        assert cfg.database == "lh_gold"
        assert cfg.base_url == "http://127.0.0.1:8030"

    def test_from_env_overrides(self) -> None:
        cfg = StarRocksConfig.from_env(
            {
                "LAKEHOUSE_STARROCKS_HOST": "fe.internal",
                "LAKEHOUSE_STARROCKS_HTTP_PORT": "8443",
                "LAKEHOUSE_STARROCKS_HTTPS": "true",
                "LAKEHOUSE_STARROCKS_DB": "lh_gold_prod",
            }
        )
        assert cfg.base_url == "https://fe.internal:8443"
        assert cfg.database == "lh_gold_prod"
