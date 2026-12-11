"""逐来源字段映射：12 个来源各一条断言，外加打标与拒收。

为什么"一个来源一条"而不是"一张参数化大表"：12 个来源的差异是**语义差异**
（哪个字段是车牌、哪个是方向、哪个是时间），参数化只能证明"跑通了"，证明不了
"取对了列"。每条用例都断言具体列值，改错映射必须红。

两类失败分开测：
- **拒收**（`SilverError`）→ 行不落表，`pipeline.rejected` 计数；
- **打标**（`quality_flags`）→ 行照写，标记留给 Gold 分列统计。
两者混在一起是 Silver 最危险的错误：把拒收做成打标，脏数据就进湖了。
"""

from __future__ import annotations

from datetime import date, datetime
from decimal import Decimal

import pytest

from lakehouse.registry import load_registry
from lakehouse.silver import common as C
from lakehouse.silver.standardize import BronzeRecord, Standardizer, standardize, target_table

from .test_silver_support import (
    DAY,
    FakeTokenizer,
    at,
    bronze_row,
    source_row,
    split_key,
    standardized,
)

SOURCES = list(
    {
        "HUAWEI_IOTDA.GantryCapture": "dwd_gantry_capture",
        "HUAWEI_IOTDA.StationCapture": "dwd_station_capture",
        "HUAWEI_IOTDA.ProvCapture": "dwd_boundary_capture",
        "HUAWEI_IOTDA.ServiceAreaCapture": "dwd_service_area_capture",
        "HUAWEI_IOTDA.BorderWeighingCapture": "dwd_weigh_event",
        "HUAWEI_IOTDA.FeeRecord": "dwd_toll_transaction",
        "HUAWEI_IOTDA.FeeStationEnter": "dwd_toll_entry",
        "HUAWEI_IOTDA.FeeStationExit": "dwd_toll_exit",
        "GPS_PLATFORM.VehicleLocation": "dwd_vehicle_location",
        "INCIDENT_PLATFORM.TrafficIncident": "dwd_incident",
        "DEVICE_PLATFORM.DeviceStatus": "dwd_device_status",
        "ETC_CENTER.TollSettlement": "dwd_toll_settlement",
    }.items()
)


class TestSourceRouting:
    @pytest.mark.parametrize("key,table", SOURCES)
    def test_source_lands_in_its_table(self, key, table) -> None:
        registry = load_registry()
        source = registry.get(*split_key(key))
        assert target_table(source).name == table

    @pytest.mark.parametrize("key,table", SOURCES)
    def test_every_row_has_all_columns_of_its_table(self, key, table) -> None:
        from lakehouse.silver.tables import TABLES

        row = standardized(key)
        assert set(row) == set(TABLES[table].column_names)

    def test_unregistered_source_is_rejected(self) -> None:
        row = bronze_row(
            event_id="e1",
            source_system="UNKNOWN",
            source_event_type="Nothing",
            payload={},
        )
        record = BronzeRecord.from_row(row)
        with pytest.raises(C.SilverError) as exc:
            Standardizer().build(record)
        assert exc.value.code == "REGISTRY"


class TestEnvelopeColumns:
    def test_envelope_fields_copied_verbatim(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture", minutes=30)
        assert row["source_system"] == "HUAWEI_IOTDA"
        assert row["source_event_type"] == "GantryCapture"
        assert row["event_type"] == "GANTRY_PASS"
        assert row["source_key"] == "HUAWEI_IOTDA:GantryCapture:1"
        assert row["operation"] == "INSERT"
        assert row["event_time"] == at(30)
        assert row["business_date"] == DAY
        assert row["load_date"] == DAY
        assert row["is_current"] is True
        assert row["is_deleted"] is False
        assert row["algorithm_version"] == C.ALGORITHM_VERSION

    def test_business_date_uses_source_timezone_not_utc(self) -> None:
        """`2026-12-11T16:30Z` 在上海已是 12-12：按 UTC 切会把跨年流水记错年。"""

        row = bronze_row(
            event_id="e1",
            source_system="HUAWEI_IOTDA",
            source_event_type="GantryCapture",
            payload={"gantrycode": "G1"},
            event_time=datetime(2026, 12, 11, 16, 30),
            business_date=date(2026, 12, 12),
        )
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        out = standardize(record, source)
        assert out["business_date"] == date(2026, 12, 12)

    def test_delete_writes_tombstone_only(self) -> None:
        """DELETE 不带 payload：只写"这行被删了"，不臆造字段值。"""

        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["operation"] = "DELETE"
        row["tombstone"] = True
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        out = standardize(record, source)
        assert out["is_deleted"] is True
        assert out["quality_flags"] == []
        assert out["gantry_id"] is None
        assert out["plate_key"] is None


class TestGantry:
    def test_capture_fields(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture")
        assert row["gantry_id"] == "G001"
        assert row["facility_id"] == "G001"
        assert row["lane_code"] == "L1"
        assert row["vehicle_type_code"] == "CAR"  # cartypecode 9 → CAR
        assert row["travel_direction"] == "UP"  # maindirection 0 → UP
        assert row["passage_direction"] == "NONE"  # 门架恒 NONE，不读源值
        assert row["speed_kph"] == Decimal("88.50")
        assert row["confidence"] == 95
        assert row["media_id"] == "a.jpg"
        assert row["org_code"] == "ORG01"
        assert row["longitude"] == Decimal("115.912345")

    def test_media_path_is_stored_as_id_not_url(self) -> None:
        row = standardized(
            "HUAWEI_IOTDA.GantryCapture",
            snappicturepath="https://obs.example.com/bucket/2026/12/a.jpg?X-Signature=secret",
        )
        assert row["media_id"] == "a.jpg"


class TestStation:
    def test_passage_direction_from_cardirectioncode(self) -> None:
        row = standardized("HUAWEI_IOTDA.StationCapture")
        assert row["station_id"] == "ST01"
        assert row["passage_direction"] == "ENTRY"

    def test_passage_direction_does_not_poison_travel_direction(self) -> None:
        """只有进出方向、没有行驶方向时，不该打 `DIRECTION_UNKNOWN`。

        `cardirectioncode` 是**进出**方向（已进 `passage_direction`）。把它算进
        "声明了方向"，每个收费站抓拍都会背一个假标记，Gold 的"方向未知占比"
        从此恒大于 0 且无法解释。
        """

        row = standardized("HUAWEI_IOTDA.StationCapture")
        assert row["travel_direction"] == C.UNKNOWN
        assert C.DIRECTION_UNKNOWN not in row["quality_flags"]


class TestBoundary:
    def test_boundary_keeps_both_keys(self) -> None:
        row = standardized("HUAWEI_IOTDA.ProvCapture")
        assert row["boundary_id"] == "B01"
        assert row["gantry_id"] == "G900"
        assert row["facility_id"] == "B01"  # 省界优先于门架
        assert row["travel_direction"] == "DOWN"  # direction 1 → DOWN


class TestServiceArea:
    def test_stay_seconds_derived_from_entime_extime(self) -> None:
        row = standardized("HUAWEI_IOTDA.ServiceAreaCapture")
        assert row["stay_seconds"] == 1200  # 08:00 → 08:20

    def test_direct_stay_seconds_wins(self) -> None:
        row = standardized("HUAWEI_IOTDA.ServiceAreaCapture", stayseconds="600")
        assert row["stay_seconds"] == 600

    def test_reversed_times_yield_null_not_negative(self) -> None:
        row = standardized(
            "HUAWEI_IOTDA.ServiceAreaCapture",
            entime="2026-12-11 09:00:00",
            extime="2026-12-11 08:00:00",
        )
        assert row["stay_seconds"] is None

    def test_no_revenue_column_on_capture(self) -> None:
        """营收不在抓拍行上（ADR-068）：有这列就会被 SUM 放大 N 倍。"""

        row = standardized("HUAWEI_IOTDA.ServiceAreaCapture")
        assert "revenue_fen" not in row


class TestWeigh:
    def test_weight_and_overload(self) -> None:
        row = standardized("HUAWEI_IOTDA.BorderWeighingCapture")
        assert row["weigh_point_id"] == "W01"
        assert row["axle_count"] == 6
        assert row["weight_kg"] == 48000
        assert row["overload_kg"] == 2000


class TestTollTransaction:
    def test_fee_converted_to_fen_without_float_error(self) -> None:
        """19.99 元 → 1999 分；`round(19.99*100)` 在二进制浮点下会给出 1999 或 1998。"""

        row = standardized("HUAWEI_IOTDA.FeeRecord")
        assert row["fee_amount_fen"] == 1999
        assert row["transaction_type"] == "NORMAL"
        assert row["last_gantry_id"] == "G500"

    def test_station_id_prefers_exit(self) -> None:
        """09 §3：跨省交易按出口站归属。"""

        row = standardized("HUAWEI_IOTDA.FeeRecord")
        assert row["entry_station_id"] == "ST01"
        assert row["exit_station_id"] == "ST02"
        assert row["station_id"] == "ST02"
        assert row["facility_id"] == "ST02"

    def test_station_id_falls_back_to_entry(self) -> None:
        """没有出口站（现网 A.2 明确要求不得假设存在）时回退入口站，不留空。

        留空会让这笔钱在 Gold 里落进 UNKNOWN 维度：既算不出站级收费额，
        也无法在排障时追回。
        """

        row = standardized("HUAWEI_IOTDA.FeeRecord", exitstationid=None)
        assert row["exit_station_id"] is None
        assert row["station_id"] == "ST01"

    def test_plate_color_suffix_is_stripped_before_tokenizing(self) -> None:
        """`赣B21E85_1` 的 `_1` 是颜色码：带进去做 HMAC，收费与门架同一辆车对不上。"""

        tokenizer = FakeTokenizer()
        row = standardized("HUAWEI_IOTDA.FeeRecord", tokenizer=tokenizer)
        assert row["plate_masked"] == "赣B***85"
        assert row["plate_color_code"] == 1
        assert tokenizer.seen == ["赣B21E85"]

    def test_negative_fee_is_rejected(self) -> None:
        row = source_row("HUAWEI_IOTDA.FeeRecord", fee="-1")
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "FeeRecord")
        with pytest.raises(C.SilverError) as exc:
            standardize(record, source)
        assert exc.value.code == "DQ-006"


class TestTollEntryExit:
    def test_entry_time_and_direction(self) -> None:
        row = standardized("HUAWEI_IOTDA.FeeStationEnter")
        assert row["station_id"] == "ST01"
        assert row["passage_direction"] == "ENTRY"
        assert row["entry_time"] == datetime(2026, 12, 10, 23, 0)  # 07:00 上海 = 23:00Z

    def test_exit_fee_and_direction(self) -> None:
        row = standardized("HUAWEI_IOTDA.FeeStationExit")
        assert row["station_id"] == "ST02"
        assert row["passage_direction"] == "EXIT"
        assert row["fee_amount_fen"] == 3550


class TestLocation:
    def test_coordinates_fill_both_public_and_table_columns(self) -> None:
        row = standardized("GPS_PLATFORM.VehicleLocation")
        assert row["device_id"] == "DEV-GPS-1"
        assert row["lon"] == row["longitude"] == Decimal("115.900000")
        assert row["lat"] == row["latitude"] == Decimal("28.600000")
        assert row["accuracy_m"] == Decimal("5.00")

    def test_out_of_range_coordinate_is_flagged_and_nulled(self) -> None:
        row = standardized("GPS_PLATFORM.VehicleLocation", lon="200")
        assert row["longitude"] is None
        assert C.COORD_INVALID in row["quality_flags"]


class TestIncident:
    def test_handle_seconds_from_discovery_time(self) -> None:
        """09 §10 默认口径：起点是**发现时间**（信封 event_time），不是接报时间。

        信封 06:00 上海（= 前一日 22:00Z），解除 06:15 上海 → 900 秒。
        """

        row = standardized("INCIDENT_PLATFORM.TrafficIncident", minutes=360)
        assert row["resolved_time"] == datetime(2026, 12, 10, 22, 15)
        assert row["handle_seconds"] == 15 * 60

    def test_unresolved_incident_has_null_handle_seconds(self) -> None:
        row = standardized("INCIDENT_PLATFORM.TrafficIncident", resolvedtime=None)
        assert row["resolved_time"] is None
        assert row["handle_seconds"] is None

    def test_resolved_before_discovered_is_flagged_not_negative(self) -> None:
        """源数据把解除时间写成早于发现时间：写负数会让平均处置时长变小。"""

        row = standardized(
            "INCIDENT_PLATFORM.TrafficIncident",
            minutes=360,
            resolvedtime="2026-12-11 05:00:00",
        )
        assert row["handle_seconds"] is None
        assert C.TIME_INVALID in row["quality_flags"]


class TestDeviceStatus:
    def test_online_status_normalized(self) -> None:
        row = standardized("DEVICE_PLATFORM.DeviceStatus")
        assert row["online_status"] == "ONLINE"
        assert row["status_code"] == "1"

    def test_unknown_status_stays_unknown(self) -> None:
        row = standardized("DEVICE_PLATFORM.DeviceStatus", onlinestatus="X9")
        assert row["online_status"] == C.UNKNOWN


class TestSettlement:
    def test_amount_and_count(self) -> None:
        row = standardized("ETC_CENTER.TollSettlement")
        assert row["fee_amount_fen"] == 123456
        assert row["transaction_count"] == 88


class TestQualityFlags:
    def test_late_arrival_is_flagged(self) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["ingest_time"] = row["event_time"] + __import__("datetime").timedelta(hours=30)
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        assert C.LATE in standardize(record, source)["quality_flags"]

    def test_time_skew_is_flagged(self) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["ingest_time"] = row["event_time"] + __import__("datetime").timedelta(hours=2)
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        assert C.TIME_SKEW in standardize(record, source)["quality_flags"]

    def test_invalid_plate_keeps_row_and_flags(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture", platenumber="无牌")
        assert row["plate_key"] is None
        assert C.PLATE_INVALID in row["quality_flags"]

    def test_low_confidence_is_flagged(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture", plateconfidence="60")
        assert C.PLATE_LOW_CONF in row["quality_flags"]

    def test_missing_media_is_flagged(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture", snappicturepath=None)
        assert C.MEDIA_MISSING in row["quality_flags"]

    def test_dimension_miss_is_flagged_when_facility_absent(self) -> None:
        row = standardized("HUAWEI_IOTDA.GantryCapture", gantrycode=None)
        assert row["facility_id"] == C.UNKNOWN
        assert C.DIM_MISS in row["quality_flags"]

    def test_duplicate_and_repair_flags(self) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["is_duplicate"] = True
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        assert C.DUPLICATE in standardize(record, source)["quality_flags"]

        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["operation"] = "REPAIR"
        record = BronzeRecord.from_row(row)
        assert C.RECOMPUTED in standardize(record, source)["quality_flags"]

    def test_missing_source_version_is_flagged(self) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["source_version"] = None
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        assert C.SOURCE_VERSION_UNKNOWN in standardize(record, source)["quality_flags"]

    def test_flags_are_sorted_and_unique(self) -> None:
        row = standardized(
            "HUAWEI_IOTDA.GantryCapture",
            platenumber="无牌",
            plateconfidence="10",
            snappicturepath=None,
        )
        flags = row["quality_flags"]
        assert flags == sorted(set(flags))
        assert len(flags) >= 3


class TestRejection:
    def test_empty_event_id(self) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["event_id"] = ""
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        with pytest.raises(C.SilverError) as exc:
            standardize(record, source)
        assert exc.value.code == "DQ-001"

    def test_unparseable_event_time(self) -> None:
        """`event_time` 是非空列且是分区来源：置空会破坏分区语义，所以拒收。"""

        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row["event_time"] = None
        record = BronzeRecord.from_row(row)
        source = load_registry().get("HUAWEI_IOTDA", "GantryCapture")
        with pytest.raises(C.SilverError) as exc:
            standardize(record, source)
        assert exc.value.code == "DQ-002"

    def test_cipher_without_protector_is_an_error_not_empty_payload(self) -> None:
        """静默当成空 payload 会写出一批"字段全空但行数对"的假数据。"""

        row = source_row("HUAWEI_IOTDA.GantryCapture")
        row.pop("payload")
        row["payload_cipher"] = b"ciphertext"
        with pytest.raises(C.SilverError) as exc:
            BronzeRecord.from_row(row, protector=None)
        assert exc.value.code == "PAYLOAD"
