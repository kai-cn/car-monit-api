"""载荷保护与车牌令牌化。

两条底线：
1. **原始 payload 不以明文落湖**。生产强制 AES-256-GCM；dev 可 gzip，但配置校验会在
   `env=prod` 时直接拒绝 gzip/none。
2. **车牌不以明文进湖仓**。`plate_token = HMAC-SHA256(key, plateGroupKey)`，带 key 版本
   前缀，支持轮换（老 token 用老 key 校验，新数据用新 key）。

密文格式（自描述，便于轮换与排障）：

    magic 4B "LKE1" | keyver 1B | nonce 12B | ciphertext+tag

不做 KMS SDK 依赖：密钥由环境/密钥管理注入，进程内只做加解密。
"""

from __future__ import annotations

import base64
import binascii
import gzip
import hashlib
import hmac
import os
from dataclasses import dataclass
from typing import Any, Mapping

import orjson
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .config import CryptoConfig

_MAGIC = b"LKE1"
_AAD = b"lakehouse:bronze:payload:v1"


class CryptoError(RuntimeError):
    pass


def decode_key(material: str, *, min_bytes: int = 16) -> bytes:
    """解析密钥材料。

    显式前缀优先：`hex:` / `base64:` / `raw:`。
    无前缀时按"十六进制优先"推断——因为 64 个 hex 字符同时也是合法 base64，
    先试 base64 会把 32 字节密钥解成 48 字节，AES-256 直接报错，且错得很隐蔽。
    生产建议一律带前缀。
    """

    raw = (material or "").strip()
    if not raw:
        raise CryptoError("密钥为空")

    lowered = raw.lower()
    for prefix in ("hex:", "base64:", "b64:", "raw:"):
        if lowered.startswith(prefix):
            body = raw[len(prefix):].strip()
            try:
                if prefix == "hex:":
                    value = bytes.fromhex(body)
                elif prefix in {"base64:", "b64:"}:
                    value = base64.b64decode(body, validate=True)
                else:
                    value = body.encode("utf-8")
            except (binascii.Error, ValueError) as exc:
                raise CryptoError(f"密钥解析失败（{prefix}）：{exc}") from exc
            if len(value) < min_bytes:
                raise CryptoError(f"密钥长度不足 {min_bytes} 字节（实际 {len(value)}）")
            return value

    if len(raw) % 2 == 0 and all(c in "0123456789abcdefABCDEF" for c in raw):
        value = bytes.fromhex(raw)
        if len(value) >= min_bytes:
            return value

    try:
        value = base64.b64decode(raw, validate=True)
        if len(value) >= min_bytes:
            return value
    except (binascii.Error, ValueError):
        pass

    value = raw.encode("utf-8")
    if len(value) >= min_bytes:
        return value
    raise CryptoError(f"密钥长度不足 {min_bytes} 字节（hex/base64/原文均不满足）")


def key_version_id(name: str, ordered: list[str]) -> int:
    """把 'v3' 这类名字映射成 1 字节版本号；非数字名按排序位置编号。"""

    if name.startswith("v") and name[1:].isdigit():
        value = int(name[1:])
    elif name.isdigit():
        value = int(name)
    else:
        value = 1 + ordered.index(name)
    if not 1 <= value <= 255:
        raise CryptoError(f"密钥版本 {name!r} 超出 1..255")
    return value


@dataclass(frozen=True)
class PayloadProtector:
    mode: str = "gzip"
    keys: Mapping[str, str] = None  # type: ignore[assignment]
    active_key: str = ""

    def __post_init__(self) -> None:
        object.__setattr__(self, "keys", dict(self.keys or {}))
        if self.mode not in {"none", "gzip", "aesgcm"}:
            raise CryptoError(f"未知 payload_mode={self.mode!r}")
        if self.mode == "aesgcm":
            if not self.active_key or self.active_key not in self.keys:
                raise CryptoError("aesgcm 模式必须配置 active key 且存在于密钥表")
            self._aesgcm()  # 提前验证密钥长度

    @classmethod
    def from_config(cls, cfg: CryptoConfig) -> "PayloadProtector":
        return cls(mode=cfg.payload_mode, keys=dict(cfg.aes_keys), active_key=cfg.active_key)

    def _ordered(self) -> list[str]:
        return sorted(self.keys)

    def _aesgcm(self) -> tuple[AESGCM, int]:
        material = decode_key(self.keys[self.active_key], min_bytes=32)
        if len(material) != 32:
            raise CryptoError("AES-256 需要 32 字节密钥")
        return AESGCM(material), key_version_id(self.active_key, self._ordered())

    def protect(self, payload: dict[str, Any]) -> bytes:
        raw = orjson.dumps(payload)
        if self.mode == "none":
            return raw
        if self.mode == "gzip":
            return gzip.compress(raw, compresslevel=6)
        cipher, version = self._aesgcm()
        nonce = os.urandom(12)
        sealed = cipher.encrypt(nonce, raw, _AAD)
        return _MAGIC + bytes([version]) + nonce + sealed

    def unprotect(self, blob: bytes) -> bytes:
        """排障/校验用；生产进程不调用。"""

        if self.mode == "none":
            return blob
        if self.mode == "gzip":
            return gzip.decompress(blob)
        if not blob.startswith(_MAGIC):
            raise CryptoError("密文头不匹配")
        version = blob[4]
        nonce, sealed = blob[5:17], blob[17:]
        for name in self._ordered():
            if key_version_id(name, self._ordered()) != version:
                continue
            cipher = AESGCM(decode_key(self.keys[name], min_bytes=32))
            return cipher.decrypt(nonce, sealed, _AAD)
        raise CryptoError(f"找不到密钥版本 {version}，无法解密")


@dataclass(frozen=True)
class PlateTokenizer:
    keys: Mapping[str, str] = None  # type: ignore[assignment]
    active_key: str = ""

    def __post_init__(self) -> None:
        object.__setattr__(self, "keys", dict(self.keys or {}))
        if self.active_key and self.active_key not in self.keys:
            raise CryptoError("active plate key 不在密钥表里")

    @classmethod
    def from_config(cls, cfg: CryptoConfig) -> "PlateTokenizer":
        return cls(keys=dict(cfg.plate_keys), active_key=cfg.active_plate_key)

    @property
    def enabled(self) -> bool:
        return bool(self.active_key and self.keys)

    def token(self, plate_group_key: str | None) -> str | None:
        if not plate_group_key:
            return None
        if not self.enabled:
            return None
        material = decode_key(self.keys[self.active_key], min_bytes=16)
        digest = hmac.new(material, plate_group_key.strip().encode("utf-8"), hashlib.sha256)
        return f"{self.active_key}:{digest.hexdigest()}"

    def verify(self, plate_group_key: str, token: str) -> bool:
        version, _, _ = token.partition(":")
        if version not in self.keys:
            return False
        material = decode_key(self.keys[version], min_bytes=16)
        digest = hmac.new(material, plate_group_key.strip().encode("utf-8"), hashlib.sha256)
        return hmac.compare_digest(f"{version}:{digest.hexdigest()}", token)
