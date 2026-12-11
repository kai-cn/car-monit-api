"""规范化：dedupe_key 三条规则、版本质量、墓碑、载荷保护、车牌令牌。"""

from __future__ import annotations

from datetime import date

import pytest

from lakehouse import normalize
from lakehouse.crypto import CryptoError, PlateTokenizer, PayloadProtector
from lakehouse.crypto import decode_key
from lakehouse.envelope import build_envelope
from lakehouse.registry import load_registry

from .conftest import base_event, make_message


def env_for(**overrides):
    return build_envelope(base_event(**overrides))


class TestDedupeKey:
    def test_rule1_source_version_wins(self) -> None:
        env = env_for(sourceVersion="LSN-100")
        key = normalize.build_dedupe_key(env, make_message(base_event(), offset=7), "sha256:x")
        assert key == f"{env.event_id}|LSN-100|INSERT"

    def test_rule2_kafka_offset_when_no_version(self) -> None:
        env = env_for(sourceVersion=None)
        msg = make_message(base_event(), partition=3, offset=42)
        key = normalize.build_dedupe_key(env, msg, "sha256:x")
        assert key == f"{env.event_id}|offset:traffic.raw.v1:3:42"

    def test_rule3_hash_when_no_offset(self) -> None:
        env = env_for(sourceVersion=None)
        key = normalize.build_dedupe_key(env, None, "sha256:abc")
        assert key == f"{env.event_id}|INSERT|sha256:abc"

    def test_same_offset_same_key(self) -> None:
        env = env_for(sourceVersion=None)
        a = normalize.build_dedupe_key(env, make_message(base_event(), offset=9), "x")
        b = normalize.build_dedupe_key(env, make_message(base_event(), offset=9), "y")
        assert a == b, "重放同一位点必须得到同一个 key，否则重复标不出来"

    def test_different_offset_different_key(self) -> None:
        env = env_for(sourceVersion=None)
        a = normalize.build_dedupe_key(env, make_message(base_event(), offset=9), "x")
        b = normalize.build_dedupe_key(env, make_message(base_event(), offset=10), "x")
        assert a != b


class TestVersionQuality:
    def test_with_version(self) -> None:
        assert normalize.version_quality(env_for(sourceVersion="1")) == "ORDERED"

    def test_without_version(self) -> None:
        assert normalize.version_quality(env_for(sourceVersion=None)) == "SOURCE_VERSION_UNKNOWN"


class TestBuildRow:
    def _row(self, **overrides):
        env = env_for(**overrides)
        msg = make_message(base_event(**overrides), offset=5)
        source = load_registry().require(env.source_system, env.source_event_type)
        ctx = normalize.NormalizeContext(
            protector=PayloadProtector(mode="gzip"),
            tokenizer=PlateTokenizer(keys={"v1": "k" * 32}, active_key="v1"),
        )
        return normalize.build_row(
            env,
            msg,
            source,
            ctx,
            ingest_id="01ARZ3NDEKTSV4RRFFQ69G5FAV",
            ingested_at=__import__("datetime").datetime(2026, 12, 11, 4, 0, 0),
        )

    def test_business_date_from_source_timezone(self) -> None:
        row = self._row(eventTime="2026-12-10T17:30:00.000Z")  # 北京时间 11 日 01:30
        assert row["business_date"] == date(2026, 12, 11)

    def test_raw_ref_and_offset(self) -> None:
        row = self._row()
        assert row["raw_ref"] == "bronze://traffic.raw.v1/0/5"
        assert row["kafka_offset"] == 5
        assert row["archive_source"] == "KAFKA"

    def test_plate_token_is_not_plaintext(self) -> None:
        row = self._row()
        assert row["plate_token"].startswith("v1:")
        assert "赣" not in row["plate_token"]

    def test_payload_is_not_plaintext(self) -> None:
        row = self._row()
        assert isinstance(row["payload_cipher"], bytes)
        assert b"big_id" not in row["payload_cipher"]

    def test_tombstone_clears_payload(self) -> None:
        event = base_event(operation="DELETE")
        event["payload"] = {}
        env = build_envelope(event)
        source = load_registry().require(env.source_system, env.source_event_type)
        ctx = normalize.NormalizeContext(
            protector=PayloadProtector(mode="gzip"), tokenizer=PlateTokenizer()
        )
        row = normalize.build_row(
            env,
            make_message(event),
            source,
            ctx,
            ingest_id="01ARZ3NDEKTSV4RRFFQ69G5FAV",
            ingested_at=__import__("datetime").datetime(2026, 12, 11),
        )
        assert row["tombstone"] is True
        assert row["payload_cipher"]


class TestPayloadProtector:
    def test_gzip_roundtrip(self) -> None:
        p = PayloadProtector(mode="gzip")
        blob = p.protect({"a": 1, "b": "中文"})
        assert p.unprotect(blob) == b'{"a":1,"b":"\xe4\xb8\xad\xe6\x96\x87"}'

    def test_aesgcm_roundtrip(self) -> None:
        p = PayloadProtector(
            mode="aesgcm", keys={"v1": "00" * 32}, active_key="v1"
        )
        blob = p.protect({"a": 1})
        assert blob[:4] == b"LKE1"
        assert p.unprotect(blob) == b'{"a":1}'

    def test_aesgcm_rejects_short_key(self) -> None:
        with pytest.raises(CryptoError):
            PayloadProtector(mode="aesgcm", keys={"v1": "short"}, active_key="v1")

    def test_aesgcm_requires_active_key(self) -> None:
        with pytest.raises(CryptoError):
            PayloadProtector(mode="aesgcm", keys={"v1": "00" * 32}, active_key="v9")

    def test_key_rotation_can_read_old_version(self) -> None:
        old = PayloadProtector(mode="aesgcm", keys={"v1": "11" * 32}, active_key="v1")
        blob = old.protect({"x": 1})
        new = PayloadProtector(
            mode="aesgcm", keys={"v1": "11" * 32, "v2": "22" * 32}, active_key="v2"
        )
        assert new.unprotect(blob) == b'{"x":1}'


class TestPlateTokenizer:
    def test_deterministic(self) -> None:
        t = PlateTokenizer(keys={"v1": "secret-key-0123456789"}, active_key="v1")
        assert t.token("赣B21E85") == t.token("赣B21E85")

    def test_different_plates_differ(self) -> None:
        t = PlateTokenizer(keys={"v1": "secret-key-0123456789"}, active_key="v1")
        assert t.token("赣B21E85") != t.token("赣B21E86")

    def test_verify(self) -> None:
        t = PlateTokenizer(keys={"v1": "secret-key-0123456789"}, active_key="v1")
        token = t.token("赣B21E85")
        assert t.verify("赣B21E85", token)
        assert not t.verify("赣B21E86", token)

    def test_empty_plate(self) -> None:
        t = PlateTokenizer(keys={"v1": "secret-key-0123456789"}, active_key="v1")
        assert t.token(None) is None
        assert t.token("") is None

    def test_disabled_returns_none(self) -> None:
        assert PlateTokenizer().token("赣B21E85") is None

    def test_decode_key_accepts_hex_base64_and_raw(self) -> None:
        import base64

        assert decode_key("00" * 32) == b"\x00" * 32
        assert decode_key("hex:" + "ab" * 32) == bytes.fromhex("ab" * 32)
        assert decode_key("base64:" + base64.b64encode(b"k" * 24).decode()) == b"k" * 24
        assert decode_key("raw:" + "p" * 20) == b"p" * 20
        assert len(decode_key(base64.b64encode(b"z" * 24).decode())) == 24
        with pytest.raises(CryptoError):
            decode_key("short")
        with pytest.raises(CryptoError):
            decode_key("hex:zz")
