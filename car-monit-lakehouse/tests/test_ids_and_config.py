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


class TestSnowflakeIdFactory:
    def test_layout_and_decode_roundtrip(self) -> None:
        factory = ids.SnowflakeIdFactory(worker_id=7)
        value = factory.new(1_800_000_000_123)
        ts, worker, seq = factory.decode(value)
        assert ts == 1_800_000_000_123
        assert worker == 7
        assert seq == 0
        assert 0 < value < (1 << 63)

    def test_monotonic_and_unique_within_same_millisecond(self) -> None:
        factory = ids.SnowflakeIdFactory(worker_id=1)
        values = [factory.new(1_800_000_000_000) for _ in range(5000)]
        assert values == sorted(values)
        assert len(set(values)) == 5000

    def test_sequence_overflow_advances_logical_millisecond(self) -> None:
        factory = ids.SnowflakeIdFactory(worker_id=1)
        values = [factory.new(1_800_000_000_000) for _ in range(4097)]
        ts_last, _, seq_last = factory.decode(values[-1])
        assert ts_last == 1_800_000_000_001
        assert seq_last == 0
        assert values[-1] > values[-2]

    def test_clock_backwards_does_not_go_back(self) -> None:
        factory = ids.SnowflakeIdFactory(worker_id=1)
        later = factory.new(2_000_000_000_000)
        earlier = factory.new(1_900_000_000_000)  # 时钟回拨
        assert earlier > later

    def test_workers_do_not_collide(self) -> None:
        a = ids.SnowflakeIdFactory(worker_id=1).new(1_800_000_000_000)
        b = ids.SnowflakeIdFactory(worker_id=2).new(1_800_000_000_000)
        assert a != b

    def test_invalid_worker_rejected(self) -> None:
        with pytest.raises(ValueError):
            ids.SnowflakeIdFactory(worker_id=-1)
        with pytest.raises(ValueError):
            ids.SnowflakeIdFactory(worker_id=1024)

    def test_timestamp_before_epoch_rejected(self) -> None:
        factory = ids.SnowflakeIdFactory(worker_id=1)
        with pytest.raises(ValueError):
            factory.new(1_000)

    def test_concurrent_threads_are_unique(self) -> None:
        import threading

        factory = ids.SnowflakeIdFactory(worker_id=3)
        out: list[int] = []
        lock = threading.Lock()

        def run() -> None:
            vals = [factory.new() for _ in range(2000)]
            with lock:
                out.extend(vals)

        threads = [threading.Thread(target=run) for _ in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert len(out) == len(set(out)) == 8000


class TestUuid7Factory:
    def test_version_variant_and_timestamp(self) -> None:
        import uuid as _uuid

        factory = ids.Uuid7Factory()
        value = factory.new(1_800_000_000_123)
        parsed = _uuid.UUID(value)
        assert parsed.version == 7
        assert parsed.variant == _uuid.RFC_4122
        assert ids.uuid7_time_ms(value) == 1_800_000_000_123
        assert ids.is_valid_uuid7(value)

    def test_monotonic_and_unique_within_same_millisecond(self) -> None:
        factory = ids.Uuid7Factory()
        values = [factory.new(1_800_000_000_000) for _ in range(5000)]
        assert values == sorted(values)
        assert len(set(values)) == 5000

    def test_clock_backwards_does_not_go_back(self) -> None:
        factory = ids.Uuid7Factory()
        later = factory.new(2_000_000_000_000)
        earlier = factory.new(1_900_000_000_000)
        assert earlier > later

    def test_deterministic_source(self) -> None:
        a = ids.Uuid7Factory(source=b"\x01\x02\x03\x04\x05\x06\x07\x08")
        b = ids.Uuid7Factory(source=b"\x01\x02\x03\x04\x05\x06\x07\x08")
        assert [a.new(1_800_000_000_000) for _ in range(3)] == [
            b.new(1_800_000_000_000) for _ in range(3)
        ]

    def test_non_v7_rejected(self) -> None:
        import uuid as _uuid

        assert not ids.is_valid_uuid7(str(_uuid.uuid4()))
        with pytest.raises(ValueError):
            ids.uuid7_time_ms(str(_uuid.uuid4()))

    def test_concurrent_threads_are_unique(self) -> None:
        import threading

        factory = ids.Uuid7Factory()
        out: list[str] = []
        lock = threading.Lock()

        def run() -> None:
            vals = [factory.new() for _ in range(1000)]
            with lock:
                out.extend(vals)

        threads = [threading.Thread(target=run) for _ in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert len(out) == len(set(out)) == 4000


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
