"""媒体键与对象键：内容寻址、幂等、可分区。

为什么 ``imageId`` 必须是 128 位
--------------------------------
261 亿对象/年下，64 位哈希的期望碰撞约 3 次/年（ADR-046）。碰撞的后果不是"报错"，
而是**两张不同的证据图片拿到同一个 id**：后写覆盖先写，法务调证时拿到的是另一辆车。
所以用 sha256 取前 26 个 base32 字符（130 位有效，字符集 32^26 ≈ 2^130）。

为什么键里必须有时间前缀
------------------------
生命周期规则按前缀生效（``capture/`` → IA → Archive → 删除）。键里没有日期，
就只能靠"对象创建时间"过期，而对象创建时间在跨区域复制、重传后会变——
一次误重传会让一批老图片重新变成"热数据"，成本直接翻倍。

为什么键里带 id 的前 4 位
------------------------
单前缀下对象数过多会撞上 OBS 的分区上限（每前缀 QPS 与列举性能）。
把 id 前缀再切一层，等于把热点从 1 个前缀摊到 65,536 个（ADR-050 的季度桶同理）。
"""
from __future__ import annotations

import base64
import hashlib
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Literal

#: Crockford base32：去掉 I/L/O/U，避免人工抄写时 0/O、1/I 混淆
_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

MediaKind = Literal["capture", "evidence", "temp"]


def base32_crockford(data: bytes) -> str:
    """无填充 base32（RFC 4648 的变体，仅替换字母表）。"""
    raw = base64.b32encode(data).decode("ascii").rstrip("=")
    return raw.translate(str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", _ALPHABET))


def image_id(sha256_hex: str) -> str:
    """``img_`` + 26 字符（130 位）。输入必须是 64 位十六进制 sha256。

    拒绝"传个短串也能过"：长度不对说明上游没算 sha256（可能传的是文件名或 uuid），
    这时候生成 id 等于把不可追溯的东西包装成可追溯的。
    """
    if not isinstance(sha256_hex, str) or len(sha256_hex) != 64:
        raise ValueError("sha256 必须是 64 位十六进制")
    try:
        digest = bytes.fromhex(sha256_hex)
    except ValueError as exc:
        raise ValueError("sha256 必须是十六进制") from exc
    return "img_" + base32_crockford(digest)[:26]


def object_key(media_id: str, captured_at: datetime, kind: MediaKind = "capture",
               ext: str = "jpg") -> str:
    """``<kind>/yyyy/MM/dd/HH/<id 前 4 位>/<id>.<ext>``。

    ``captured_at`` 用事件时间而不是上传时间：补传的历史图片必须落到它该在的日期分区，
    否则生命周期会在"上传后第 30 天"把它转冷，而它其实已经是三年前的证据。
    """
    if not media_id.startswith("img_") or len(media_id) != 30:
        raise ValueError(f"mediaId 形态不对：{media_id!r}")
    if captured_at.tzinfo is None:
        raise ValueError("captured_at 必须带时区（否则跨时区会算错日期分区）")
    if kind not in ("capture", "evidence", "temp"):
        raise ValueError(f"未知 kind：{kind!r}")
    ext = ext.lstrip(".").lower()
    if ext not in ("jpg", "jpeg", "png", "webp"):
        raise ValueError(f"不支持的扩展名：{ext!r}")
    ts = captured_at.astimezone(timezone.utc)
    return (f"{kind}/{ts:%Y/%m/%d/%H}/{media_id[4:8]}/{media_id}.{ext}")


@dataclass(frozen=True)
class ObjectRef:
    """一次写入的结果。``deduplicated=True`` 表示同内容已存在，没有产生新对象。"""

    key: str
    media_id: str
    deduplicated: bool

    def as_dict(self) -> dict:
        return {"key": self.key, "mediaId": self.media_id, "deduplicated": self.deduplicated}


def is_sha256_hex(value: str) -> bool:
    if not isinstance(value, str) or len(value) != 64:
        return False
    try:
        bytes.fromhex(value)
    except ValueError:
        return False
    return True


def sha256_of(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()
