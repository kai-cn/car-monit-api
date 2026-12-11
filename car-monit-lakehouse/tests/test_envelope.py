"""信封解析、契约校验、时间与业务日语义。"""

from __future__ import annotations

from datetime import date, datetime

import pytest

from lakehouse.envelope import (
    ContractValidator,
    EnvelopeError,
    build_envelope,
    business_date,
    decode,
    parse_timestamp,
)
from lakehouse.registry import load_registry

from .conftest import base_event


class TestTimestamp:
    def test_utc_z(self) -> None:
        assert parse_timestamp("2026-12-11T02:20:30.000Z") == datetime(2026, 12, 11, 2, 20, 30)

    def test_offset_converted_to_utc(self) -> None:
        assert parse_timestamp("2026-12-11T10:20:30+08:00") == datetime(2026, 12, 11, 2, 20, 30)

    def test_naive_uses_source_timezone(self) -> None:
        assert parse_timestamp("2026-12-11 10:20:30") == datetime(2026, 12, 11, 2, 20, 30)

    def test_empty_rejected(self) -> None:
        with pytest.raises(EnvelopeError) as exc:
            parse_timestamp("")
        assert exc.value.code == "E005"

    def test_garbage_rejected(self) -> None:
        with pytest.raises(EnvelopeError):
            parse_timestamp("昨天下午")


class TestBusinessDate:
    def test_uses_source_timezone_not_utc(self) -> None:
        # UTC 2026-12-10 17:00 = 北京时间 2026-12-11 01:00，业务日应是 11 号
        utc = datetime(2026, 12, 10, 17, 0)
        assert business_date(utc) == date(2026, 12, 11)

    def test_utc_midnight_still_previous_local_day(self) -> None:
        # UTC 2026-12-10 23:30 = 北京 2026-12-11 07:30
        assert business_date(datetime(2026, 12, 10, 23, 30)) == date(2026, 12, 11)


class TestDecode:
    def test_bytes(self) -> None:
        assert decode(b'{"a":1}') == {"a": 1}

    def test_invalid_json(self) -> None:
        with pytest.raises(EnvelopeError) as exc:
            decode(b"{not json")
        assert exc.value.code == "E001"


class TestContract:
    def test_golden_sample_passes(self) -> None:
        validator = ContractValidator(registry=load_registry())
        validator.validate(base_event())

    def test_missing_required_field_fails(self) -> None:
        validator = ContractValidator(registry=load_registry())
        event = base_event()
        del event["eventId"]
        with pytest.raises(EnvelopeError) as exc:
            validator.validate(event)
        assert exc.value.code == "E001"
        assert "eventId" in str(exc.value)

    def test_wrong_operation_enum_fails(self) -> None:
        validator = ContractValidator(registry=load_registry())
        event = base_event(operation="UPSERT")
        with pytest.raises(EnvelopeError):
            validator.validate(event)

    def test_payload_missing_primary_key_fails(self) -> None:
        validator = ContractValidator(registry=load_registry())
        event = base_event()
        event["payload"].pop("big_id", None)
        with pytest.raises(EnvelopeError) as exc:
            validator.validate(event)
        assert "big_id" in str(exc.value)

    def test_unknown_source_rejected_by_enum(self) -> None:
        """未注册来源在契约层就被拒——注册表是唯一来源，不做"先收后补"。"""

        validator = ContractValidator(registry=load_registry())
        event = base_event(sourceSystem="GHOST", sourceEventType="Nope")
        with pytest.raises(EnvelopeError) as exc:
            validator.validate(event)
        assert "sourceSystem" in str(exc.value)
        assert not validator.has_source_schema("GHOST", "Nope")

    def test_every_registered_source_has_schema(self) -> None:
        registry = load_registry()
        validator = ContractValidator(registry=registry)
        missing = [s.key for s in registry if not validator.has_source_schema(s.source_system, s.source_event_type)]
        assert missing == []


class TestEnvelope:
    def test_build(self) -> None:
        env = build_envelope(base_event())
        assert env.event_id.startswith("IOTDA:")
        assert env.operation == "INSERT"
        assert env.event_time == datetime(2026, 12, 11, 2, 20, 30)
        assert env.payload["big_id"] == "SAMPLE-0001"

    def test_payload_must_be_object(self) -> None:
        event = base_event()
        event["payload"] = [1, 2, 3]
        with pytest.raises(EnvelopeError):
            build_envelope(event)

    def test_schema_version_must_be_int(self) -> None:
        event = base_event()
        event["schemaVersion"] = "one"
        with pytest.raises(EnvelopeError):
            build_envelope(event)
