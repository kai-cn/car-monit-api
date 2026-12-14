"""ULID 与配置校验。"""

from __future__ import annotations

import pytest

from lakehouse import ids
from lakehouse.config import Config, ConfigError


class TestUlid:
    def test_length_and_alphabet(self) -> None:
        value = ids.new_ulid()
        assert len(value) == 26
        assert ids.is_valid(value)
        assert set(value) <= set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    def test_monotonic_within_same_millisecond(self) -> None:
        factory = ids.UlidFactory(source=b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a")
        values = [factory.new(1_700_000_000_000) for _ in range(1000)]
        assert values == sorted(values)
        assert len(set(values)) == 1000

    def test_clock_backwards_does_not_go_back(self) -> None:
        factory = ids.UlidFactory(source=b"\x00" * 10)
        later = factory.new(2_000)
        earlier = factory.new(1_000)  # 时钟回拨
        assert earlier > later

    def test_decode_roundtrip(self) -> None:
        value = ids.UlidFactory().new(1_700_000_000_123)
        ts, _ = ids.decode(value)
        assert ts == 1_700_000_000_123

    def test_invalid_rejected(self) -> None:
        assert not ids.is_valid("too-short")
        assert not ids.is_valid("I" * 26 + "0")  # 长度 27
        with pytest.raises(ValueError):
            ids.encode(-1, 0)


class TestConfig:
    def test_dev_defaults_load(self, tmp_path) -> None:
        cfg = Config.load({"LAKEHOUSE_CATALOG_URI": f"sqlite:///{tmp_path}/c.db"})
        assert cfg.identifier == "bronze.bronze_raw_event"
        assert cfg.fqn == "lake.bronze.bronze_raw_event"

    def test_prod_requires_encryption(self) -> None:
        with pytest.raises(ConfigError) as exc:
            Config.load(
                {
                    "LAKEHOUSE_ENV": "prod",
                    "LAKEHOUSE_PAYLOAD_MODE": "gzip",
                    "LAKEHOUSE_CATALOG_TYPE": "rest",
                    "LAKEHOUSE_CATALOG_URI": "http://catalog:8181",
                }
            )
        assert any("aesgcm" in p for p in exc.value.problems)

    def test_prod_requires_plate_key_and_token_and_tls(self) -> None:
        with pytest.raises(ConfigError) as exc:
            Config.load(
                {
                    "LAKEHOUSE_ENV": "prod",
                    "LAKEHOUSE_PAYLOAD_MODE": "aesgcm",
                    "LAKEHOUSE_AES_KEYS": '{"v1":"00000000000000000000000000000000"}',
                    "LAKEHOUSE_AES_ACTIVE_KEY": "v1",
                    "LAKEHOUSE_CATALOG_TYPE": "rest",
                    "LAKEHOUSE_CATALOG_URI": "http://catalog:8181",
                }
            )
        problems = " ".join(exc.value.problems)
        assert "车牌" in problems
        assert "API_TOKEN" in problems
        assert "PLAINTEXT" in problems
        assert "DLQ_TOPIC" in problems

    def test_prod_rejects_sqlite_catalog(self) -> None:
        with pytest.raises(ConfigError) as exc:
            Config.load(
                {
                    "LAKEHOUSE_ENV": "prod",
                    "LAKEHOUSE_PAYLOAD_MODE": "aesgcm",
                    "LAKEHOUSE_AES_KEYS": '{"v1":"00000000000000000000000000000000"}',
                    "LAKEHOUSE_AES_ACTIVE_KEY": "v1",
                    "LAKEHOUSE_PLATE_HMAC_KEYS": '{"v1":"k-0123456789abcdef"}',
                    "LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY": "v1",
                    "LAKEHOUSE_API_TOKEN": "x" * 40,
                    "LAKEHOUSE_KAFKA_SECURITY_PROTOCOL": "SASL_SSL",
                }
            )
        assert any("sqlite" in p for p in exc.value.problems)

    def test_active_key_must_exist(self) -> None:
        with pytest.raises(ConfigError) as exc:
            Config.load(
                {
                    "LAKEHOUSE_PAYLOAD_MODE": "aesgcm",
                    "LAKEHOUSE_AES_KEYS": '{"v1":"00000000000000000000000000000000"}',
                    "LAKEHOUSE_AES_ACTIVE_KEY": "v2",
                }
            )
        assert any("不在" in p for p in exc.value.problems)

    def test_redacted_hides_secrets(self, cfg: Config) -> None:
        cfg = cfg.with_overrides()
        data = cfg.redacted()
        assert data["api"]["token"] == "***"
        assert data["kafka"]["sasl_password"] == ""
