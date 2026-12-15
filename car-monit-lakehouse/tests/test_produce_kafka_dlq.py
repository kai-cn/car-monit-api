"""DLQ 重放脚本：新格式（PayloadProtector 封装）与旧格式的还原。

ADR-UNIFIED-012 之后 `rawB64` 是受保护的封装而不是原始字节，且明文 `key`
被 `keySha256` 取代。`produce_kafka.py --from-dlq` 若不解封，会把密文当事件
重新投递，并丢掉 Kafka key（破坏按车牌分区）。
"""

from __future__ import annotations

import base64
import importlib.util
import json
from pathlib import Path

from lakehouse.config import Config
from lakehouse.crypto import PayloadProtector
from lakehouse.dlq import build_record
from lakehouse.message import Message

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "produce_kafka.py"


def _load_script():
    spec = importlib.util.spec_from_file_location("produce_kafka_under_test", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def _write(path: Path, records: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(r, ensure_ascii=False) for r in records) + "\n",
        encoding="utf-8",
    )


def _dlq_record(protector: PayloadProtector, value: bytes, key: bytes | None) -> dict:
    msg = Message(topic="traffic.raw.v1", partition=0, offset=7, value=value, key=key)
    return build_record(msg, code="E001", message="bad json", protector=protector)


class TestFromDlq:
    def test_gzip_record_restores_original_value_and_key(self, tmp_path, monkeypatch) -> None:
        monkeypatch.setenv("LAKEHOUSE_PAYLOAD_MODE", "gzip")
        protector = PayloadProtector(mode="gzip")
        value = '{"eventId":"e1","plate":"京A12345"}'.encode()
        key = b"plate:abc123"
        path = tmp_path / "dlq.jsonl"
        _write(path, [_dlq_record(protector, value, key)])

        assert _load_script().load_records(path, from_dlq=True) == [(key, value)]

    def test_aesgcm_record_is_decrypted(self, tmp_path, monkeypatch) -> None:
        monkeypatch.setenv("LAKEHOUSE_PAYLOAD_MODE", "aesgcm")
        monkeypatch.setenv("LAKEHOUSE_AES_KEYS", json.dumps({"v1": "0f" * 32}))
        monkeypatch.setenv("LAKEHOUSE_AES_ACTIVE_KEY", "v1")
        protector = PayloadProtector.from_config(Config.load().crypto)
        value = b"not-json"
        path = tmp_path / "dlq.jsonl"
        _write(path, [_dlq_record(protector, value, None)])

        assert _load_script().load_records(path, from_dlq=True) == [(None, value)]

    def test_legacy_record_without_raw_protection_is_passed_through(self, tmp_path) -> None:
        path = tmp_path / "legacy.jsonl"
        _write(
            path,
            [
                {
                    "code": "E001",
                    "rawB64": base64.b64encode(b"not-json").decode("ascii"),
                    "key": "plate:old",
                }
            ],
        )

        assert _load_script().load_records(path, from_dlq=True) == [(b"plate:old", b"not-json")]
