"""Silver 表结构不变量：公共列、PII、主键、生产者登记、Arrow 往返。

这些断言守的是**层间契约的物理面**：列名、列序、可空性、类型。C 线（Gold）按
名字读列，改一个名字或把可空改成非空，Gold 要到运行时才炸——那时已经跑完半天。

三条硬约束（`silver/tables.py` 模块 docstring 第 1–3 条）逐条有用例：
公共列一个不少、不得出现明文车牌列、主键用 `event_id` / `point_uuid`。
"""

from __future__ import annotations

from datetime import date, datetime
from decimal import Decimal

import pyarrow as pa
import pytest

from lakehouse.silver import tables as st
from lakehouse.silver.common import KNOWN_FLAGS

from .test_silver_support import DAY, silver_catalog


class TestCommonColumns:
    def test_every_table_has_the_frozen_common_columns(self) -> None:
        for name, spec in st.TABLES.items():
            columns = set(spec.column_names)
            missing = set(st.COMMON_COLUMNS) - columns
            assert not missing, f"{name} 缺公共列 {sorted(missing)}"

    def test_common_head_order_is_the_contract(self) -> None:
        """五个设施列必须紧跟 `plate_color_code`（Gold 的镜像按这个顺序抄）。"""

        expected = (
            "event_id",
            "event_type",
            "source_system",
            "source_event_type",
            "source_key",
            "source_version",
            "operation",
            "event_time",
            "business_date",
            "ingest_time",
            "plate_key",
            "plate_masked",
            "plate_color_code",
            "facility_id",
            "facility_code",
            "org_code",
            "longitude",
            "latitude",
        )
        assert tuple(f.name for f in st.COMMON_HEAD) == expected

    def test_all_tables_start_with_event_id(self) -> None:
        for name, spec in st.TABLES.items():
            assert spec.column_names[0] == "event_id", name

    def test_column_names_are_unique_per_table(self) -> None:
        for name, spec in st.TABLES.items():
            assert len(spec.column_names) == len(set(spec.column_names)), name


class TestPii:
    def test_no_plaintext_plate_column(self) -> None:
        """明文车牌进湖仓一次就删不干净（Iceberg 快照、备份、下游同步都会留副本）。"""

        banned = {"plate", "plate_no", "platenumber", "plate_number", "vehicle_plate"}
        for name, spec in st.TABLES.items():
            assert not (set(spec.column_names) & banned), name

    def test_plate_is_tokenized_and_masked(self) -> None:
        for name, spec in st.TABLES.items():
            columns = set(spec.column_names)
            assert "plate_key" in columns and "plate_masked" in columns, name

    def test_plate_key_is_nullable(self) -> None:
        """不是所有来源都有车牌（事件/设备/结算），非空会逼着实现者填假值。"""

        for name, spec in st.TABLES.items():
            field = next(f for f in spec.fields if f.name == "plate_key")
            assert field.required is False, name


class TestPrimaryKeys:
    def test_event_id_is_required_everywhere(self) -> None:
        for name, spec in st.TABLES.items():
            field = next(f for f in spec.fields if f.name == "event_id")
            assert field.required is True, name

    def test_trajectory_point_uses_point_uuid(self) -> None:
        """轨迹点 append-only，主键是 `point_uuid`（不依赖到达顺序）。"""

        spec = st.TABLES["dwd_trajectory_point"]
        field = next(f for f in spec.fields if f.name == "point_uuid")
        assert field.required is True

    def test_trajectory_id_coexists_with_cid(self) -> None:
        """ADR-017：湖仓主键用 trajectoryId，`cid` 只作在线兼容列保留。"""

        columns = st.TABLES["dwd_vehicle_trajectory"].column_names
        assert "trajectory_id" in columns and "cid" in columns


class TestLayerContractColumns:
    """第三轮补的列：Gold 指标的分子/分母必须真的存在（否则永远 INPUT_MISSING）。"""

    def test_toll_transaction_has_station_id(self) -> None:
        assert "station_id" in st.TABLES["dwd_toll_transaction"].column_names

    def test_incident_has_handle_seconds(self) -> None:
        assert "handle_seconds" in st.TABLES["dwd_incident"].column_names

    def test_device_availability_shape(self) -> None:
        columns = set(st.TABLES["dwd_device_availability"].column_names)
        assert {
            "device_id",
            "device_type",
            "online_minutes",
            "expected_minutes",
            "actual_samples",
            "expected_samples",
        } <= columns

    def test_service_area_revenue_is_its_own_table(self) -> None:
        """营收不能挂在抓拍行上：同一天 N 条抓拍会把营收放大 N 倍。"""

        revenue = set(st.TABLES["dwd_service_area_revenue"].column_names)
        assert {"service_area_id", "revenue_fen"} <= revenue
        assert "revenue_fen" not in st.TABLES["dwd_service_area_capture"].column_names


class TestFrozen:
    def test_all_tables_are_frozen(self) -> None:
        """全部表都有下游消费者，没有"可以随便改"的表。"""

        assert set(st.FROZEN_TABLES) == set(st.TABLES)

    def test_source_mapping_covers_all_registered_sources(self, registry) -> None:
        keys = {s.key for s in registry}
        assert keys == set(st.SOURCE_TABLE), "12 个来源必须一一映射到目标表"

    def test_every_table_has_a_producer(self) -> None:
        for name in st.TABLES:
            assert st.producer_of(name) is not None, f"{name} 没有登记生产者"

    def test_pending_tables_are_declared_not_hidden(self) -> None:
        """无生产者的表必须显式登记为 pending/external，不能"看起来正常"。"""

        pending = {
            name for name in st.TABLES if st.producer_of(name)[0] == st.PRODUCER_PENDING
        }
        assert pending == {"dwd_service_area_revenue"}

    def test_event_producers_match_source_table(self) -> None:
        for source, table in st.SOURCE_TABLE.items():
            kind, detail = st.producer_of(table)
            assert kind == st.PRODUCER_EVENT
            assert source in detail


class TestArrowRoundTrip:
    def test_rows_to_arrow_keeps_types_and_nulls(self, silver_catalog) -> None:
        spec = st.TABLES["dwd_gantry_capture"]
        table = st.ensure_table(silver_catalog, spec)
        arrow = st.table_arrow_schema(table)
        rows = [
            {
                "event_id": "e1",
                "event_type": "GANTRY_PASS",
                "source_system": "S",
                "source_event_type": "GantryCapture",
                "source_key": "k1",
                "event_time": datetime(2026, 12, 11, 1, 0),
                "business_date": DAY,
                "ingest_time": datetime(2026, 12, 11, 1, 0),
                "longitude": Decimal("115.912345"),
                "quality_flags": [],
                "is_current": True,
                "is_deleted": False,
                "load_date": DAY,
            }
        ]
        built = st.rows_to_arrow(spec, rows, arrow_schema=arrow)
        assert built.schema.field("longitude").type == arrow.field("longitude").type
        assert built.num_rows == 1
        # 未给的可空列必须是 null，不是 0 / 空串
        assert built.column("gantry_id").to_pylist() == [None]

    def test_empty_rows_produce_typed_empty_table(self, silver_catalog) -> None:
        spec = st.TABLES["dwd_incident"]
        table = st.ensure_table(silver_catalog, spec)
        built = st.rows_to_arrow(spec, [], arrow_schema=st.table_arrow_schema(table))
        assert built.num_rows == 0
        assert built.schema.names == list(spec.column_names)

    def test_missing_required_column_raises_instead_of_filling_null(self, silver_catalog) -> None:
        """公共列缺失说明映射写错了：宁可当场炸，也不要写一批列全空的假数据。"""

        spec = st.TABLES["dwd_incident"]
        table = st.ensure_table(silver_catalog, spec)
        # 缺的是**非空**公共列（event_type），cast 到 Iceberg 的 non-nullable 时失败；
        # 可空列缺失仍允许为 null（那是合法的"源里没有"）。
        with pytest.raises(ValueError):
            st.rows_to_arrow(
                spec,
                [{"event_id": "e1", "business_date": DAY}],
                arrow_schema=st.table_arrow_schema(table),
            )


class TestEnsureTable:
    def test_create_is_idempotent(self, silver_catalog) -> None:
        spec = st.TABLES["dwd_toll_transaction"]
        first = st.ensure_table(silver_catalog, spec)
        second = st.ensure_table(silver_catalog, spec)
        assert first.schema().fields == second.schema().fields

    def test_schema_drift_is_rejected(self, silver_catalog) -> None:
        """既有表少一列时拒绝继续写：静默演进等于让 Gold 在运行期才发现列没了。"""

        spec = st.TABLES["dwd_station_capture"]
        table = st.ensure_table(silver_catalog, spec)
        # 模拟"表里少了一列"：直接改代码侧定义，再拿它去校验既有表
        broken = st.TableSpec(
            name=spec.name,
            fields=tuple(f for f in spec.fields if f.name != "lane_id"),
            comment=spec.comment,
        )
        with pytest.raises(st.SilverError) as exc:
            st._verify_table(table, broken)
        assert "lane_id" in str(exc.value)

    def test_partition_is_business_date_day(self, silver_catalog) -> None:
        table = st.ensure_table(silver_catalog, st.TABLES["dwd_gantry_capture"])
        spec = table.spec()
        assert len(spec.fields) == 1
        assert spec.fields[0].name == st.PARTITION_NAME
        assert table.schema().find_field(st.PARTITION_SOURCE).field_id == spec.fields[0].source_id

    def test_unknown_table_name_is_rejected(self, silver_catalog) -> None:
        with pytest.raises(st.SilverError):
            st.ensure_silver_tables(silver_catalog, only=["dwd_not_exists"])


class TestFlagsVocabulary:
    def test_known_flags_are_upper_snake(self) -> None:
        for flag in KNOWN_FLAGS:
            assert flag == flag.upper()
            assert " " not in flag

    def test_flags_are_unique(self) -> None:
        assert len(KNOWN_FLAGS) == len(set(KNOWN_FLAGS))
