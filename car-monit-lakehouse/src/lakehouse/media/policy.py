"""媒体访问策略：签名 URL TTL、分层阈值、删除审计。

三个数字都有明确的"为什么不是别的值"
------------------------------------
- **URL TTL 300/600/3600s**：300 是默认（详情页一次打开够用），600 给批量导出，
  3600 只给缩略图 CDN 回源。TTL 越短越安全，但太短会让页面翻页时图片 403——
  用户会刷新，刷新会再打一次 API，反而放大压力。
- **分层 30/90/365**：与 05 §7.1 一致，任何一处改动必须同时改
  `tests/lifecycle/lifecycle_sim.py` 与本文件，否则成本模型与真实账单会分叉。
- **证据 1095 天**：WORM 期内**不允许**任何过期删除命中；删除必须走特权 + 审批 + 证书。

删除为什么要"证书"
------------------
删除是唯一不可逆的操作。只写一条日志，事后无法证明"删的是哪一个对象、谁批的、
内容哈希是多少"。证书里带 sha256，才能在争议时证明"删掉的就是那张图"，而不是"某张图"。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from typing import Literal

TtlPurpose = Literal["detail", "export", "thumbnail"]

#: 签名 URL 有效期（秒），见 05 §7.3 与 04 §5.10
TTL_SECONDS: dict[str, int] = {
    "detail": 300,
    "export": 600,
    "thumbnail": 3600,
}

#: 分层阈值（天，左闭右开），与 05 §7.1 / lifecycle_sim 一致
TIER_STANDARD_UNTIL = 30
TIER_IA_UNTIL = 90
TIER_ARCHIVE_UNTIL = 365
EVIDENCE_RETENTION_DAYS = 1095
TEMP_RETENTION_DAYS = 7


def ttl_for(purpose: str) -> int:
    if purpose not in TTL_SECONDS:
        raise ValueError(f"未知用途 {purpose!r}，可选：{sorted(TTL_SECONDS)}")
    return TTL_SECONDS[purpose]


def expires_at(purpose: str, now: datetime | None = None) -> datetime:
    now = now or datetime.now(timezone.utc)
    if now.tzinfo is None:
        raise ValueError("now 必须带时区")
    return now + timedelta(seconds=ttl_for(purpose))


def tier_for(age_days: int, kind: str = "capture") -> str | None:
    """按年龄判层；``None`` 表示应删除。证据桶走 WORM，永不由本函数判删除。"""
    if age_days < 0:
        raise ValueError("age 不能为负")
    if kind == "evidence":
        return "STANDARD" if age_days < TIER_IA_UNTIL else "ARCHIVE"
    if kind == "temp":
        return None if age_days >= TEMP_RETENTION_DAYS else "STANDARD"
    if age_days < TIER_STANDARD_UNTIL:
        return "STANDARD"
    if age_days < TIER_IA_UNTIL:
        return "IA"
    if age_days < TIER_ARCHIVE_UNTIL:
        return "ARCHIVE"
    return None


@dataclass(frozen=True)
class DeletionRequest:
    media_id: str
    sha256: str
    reason: str
    operator: str
    approver: str
    kind: str = "capture"
    requested_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))

    def validate(self) -> None:
        if not self.media_id.startswith("img_") or len(self.media_id) != 30:
            raise ValueError("mediaId 形态不对")
        if len(self.sha256) != 64:
            raise ValueError("sha256 缺失：删除证书必须能证明删的是哪一个对象")
        if not self.reason.strip():
            raise ValueError("删除原因必填")
        if not self.operator.strip() or not self.approver.strip():
            raise ValueError("删除必须双人（操作人 + 审批人）")
        if self.operator.strip() == self.approver.strip():
            raise ValueError("操作人与审批人不能是同一人")
        if self.kind == "evidence":
            # WORM 期内不允许普通删除；法务保全只能走特权通道并单独留痕
            raise ValueError("证据对象处于 WORM 保全期，禁止普通删除")


@dataclass(frozen=True)
class DeletionCertificate:
    media_id: str
    sha256: str
    reason: str
    operator: str
    approver: str
    deleted_at: datetime
    object_key: str

    def as_dict(self) -> dict:
        return {
            "mediaId": self.media_id,
            "sha256": self.sha256,
            "reason": self.reason,
            "operator": self.operator,
            "approver": self.approver,
            "deletedAt": self.deleted_at.isoformat(),
            "objectKey": self.object_key,
            "certificateVersion": "v1",
        }


def build_certificate(request: DeletionRequest, object_key: str,
                      now: datetime | None = None) -> DeletionCertificate:
    request.validate()
    return DeletionCertificate(
        media_id=request.media_id,
        sha256=request.sha256,
        reason=request.reason.strip(),
        operator=request.operator.strip(),
        approver=request.approver.strip(),
        deleted_at=(now or datetime.now(timezone.utc)),
        object_key=object_key,
    )
