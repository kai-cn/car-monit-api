"""查询 API 的公共零件：Envelope、错误体、游标、时间窗。

为什么单独一层
--------------
14 个业务接口如果各写各的响应包装，最先崩的是**一致性**：有的返回
``{"data": ...}``、有的返回裸数组，前端就得为每个接口写一套解析。
契约（``lakehouse-api.yaml``）把外层固定成 ``Envelope``，这里就把它做成
唯一的构造入口——想加字段先改这里，改一处全体生效。
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import json
import uuid
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from typing import Any, Mapping, Sequence

from fastapi import HTTPException
from fastapi.responses import JSONResponse

#: 契约 ``Meta.source`` 的枚举。没有"直接扫 Iceberg"这一项——见 `source_label()`。
SOURCE_ENUM = ("GAUSS", "ES", "STARROCKS", "TRINO", "CACHE", "OBS")


class ApiError(HTTPException):
    """带契约错误码的 HTTPException。

    FastAPI 默认的 ``{"detail": ...}`` 不符合契约（契约要 ``code/message/requestId``），
    所以统一在这里转换，而不是给每个路由挂 exception_handler——后者容易漏。
    """

    def __init__(
        self,
        status: int,
        code: str,
        message: str,
        *,
        headers: Mapping[str, str] | None = None,
    ) -> None:
        super().__init__(status_code=status, detail=message, headers=dict(headers or {}))
        self.code = code
        self.message = message


def error_response(exc: ApiError, request_id: str) -> JSONResponse:
    return JSONResponse(
        status_code=exc.status_code,
        content={"code": exc.code, "message": exc.message, "requestId": request_id},
        headers=exc.headers,
    )


def bad_request(message: str) -> ApiError:
    return ApiError(400, "BAD_REQUEST", message)


def not_found(message: str) -> ApiError:
    return ApiError(404, "NOT_FOUND", message)


def unavailable(message: str) -> ApiError:
    """503 专用：**"查不到"和"没得查"必须分开**。

    表不存在、上游没写入时返回 200 + 空数组，是最危险的一种"成功"——
    页面显示 0，没人会去查。所以这类情况一律 503 并写明原因。
    """

    return ApiError(503, "UNAVAILABLE", message)


def too_broad(message: str) -> ApiError:
    return ApiError(413, "QUERY_TOO_BROAD", message)


def forbidden(message: str) -> ApiError:
    return ApiError(403, "FORBIDDEN", message)


# ---------------------------------------------------------------------------
# 时间窗
# ---------------------------------------------------------------------------
#: 各接口允许的最大查询跨度。不是拍脑袋：抓拍明细按天分区，31 天≈31 个分区，
#: 单次扫描仍在秒级；指标表是 5m/1h 粒度，90 天才几十万行。再大请走导出（T-17）。
MAX_SPAN = {
    "captures": timedelta(days=31),
    "trajectories": timedelta(days=31),
    "metrics": timedelta(days=90),
}


def parse_time(raw: str | None, *, name: str) -> datetime | None:
    if not raw:
        return None
    text = raw.strip().replace("Z", "+00:00")
    try:
        value = datetime.fromisoformat(text)
    except ValueError:
        raise bad_request(f"{name} 不是合法的 ISO-8601 时间：{raw!r}") from None
    if value.tzinfo is None:
        # 契约里所有时间都是带时区的；naive 当 UTC 处理比当本地时间安全
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


@dataclass(frozen=True)
class Window:
    start: datetime
    end: datetime

    @property
    def seconds(self) -> float:
        return (self.end - self.start).total_seconds()

    def business_dates(self) -> list[date]:
        """覆盖到的上海业务日（含首尾）。Iceberg 分区按业务日，用它做裁剪。"""

        sh = timezone(timedelta(hours=8))
        first = self.start.astimezone(sh).date()
        last = (self.end - timedelta(microseconds=1)).astimezone(sh).date()
        return [first + timedelta(days=i) for i in range((last - first).days + 1)]


def require_window(
    start: str | None,
    end: str | None,
    *,
    kind: str,
    default_span: timedelta = timedelta(hours=1),
) -> Window:
    """解析并校验时间窗。

    ``end`` 缺省时按 ``start + default_span`` 补齐（前端"最近一小时"很常见）；
    ``start`` 缺省则拒绝——不给起点的全表扫描没有任何分区能裁掉。
    """

    s = parse_time(start, name="startTime")
    e = parse_time(end, name="endTime")
    if s is None and e is None:
        raise bad_request("必须提供 startTime（可选 endTime）")
    if s is None:
        assert e is not None
        s = e - default_span
    if e is None:
        e = s + default_span
    if e <= s:
        raise bad_request("endTime 必须晚于 startTime")
    span = e - s
    limit = MAX_SPAN.get(kind)
    if limit and span > limit:
        raise bad_request(
            f"查询跨度 {span} 超过 {kind} 的上限 {limit}；更大的范围请走导出接口"
        )
    return Window(s, e)


# ---------------------------------------------------------------------------
# 游标
# ---------------------------------------------------------------------------
def _cursor_checksum(body: str) -> str:
    return hashlib.sha256(body.encode("utf-8")).hexdigest()[:12]


def _encode_value(value: Any) -> Any:
    """时间要带类型标记。

    直接 ``default=str`` 会把 datetime 变成字符串，回读时与行里的 datetime
    比较就是 ``datetime < str``——TypeError，而且只在翻第二页时才炸。
    """

    if isinstance(value, datetime):
        return {"__dt__": value.isoformat()}
    if isinstance(value, date):
        return {"__d__": value.isoformat()}
    return value


def _decode_value(value: Any) -> Any:
    if isinstance(value, dict):
        if "__dt__" in value:
            return datetime.fromisoformat(value["__dt__"])
        if "__d__" in value:
            return date.fromisoformat(value["__d__"])
    return value


def encode_cursor(values: Sequence[Any]) -> str:
    """把排序键编码成不透明游标。

    带校验和是为了让"游标被改过"和"游标过期"能区分开：前者 400，后者 400 但
    提示重新查询。没有校验和时，篡改一个数字只会让结果从中间某处开始，
    调用方完全看不出来——分页静默错位比报错难查得多。
    """

    body = json.dumps(
        [_encode_value(v) for v in values], ensure_ascii=False, separators=(",", ":")
    )
    token = base64.urlsafe_b64encode(body.encode("utf-8")).decode("ascii").rstrip("=")
    return f"{token}.{_cursor_checksum(body)}"


def decode_cursor(raw: str, *, expected: int) -> list[Any]:
    try:
        token, _, checksum = raw.rpartition(".")
        if not token or not checksum:
            raise ValueError("缺少校验和")
        padded = token + "=" * (-len(token) % 4)
        body = base64.urlsafe_b64decode(padded.encode("ascii")).decode("utf-8")
        if _cursor_checksum(body) != checksum:
            raise ValueError("校验和不匹配")
        values = [_decode_value(v) for v in json.loads(body)]
    except (ValueError, binascii.Error, UnicodeDecodeError) as exc:
        raise bad_request(f"cursor 非法：{exc}") from None
    if not isinstance(values, list) or len(values) != expected:
        raise bad_request("cursor 与当前查询不匹配（排序键数量不同），请重新查询")
    return values


# ---------------------------------------------------------------------------
# Envelope
# ---------------------------------------------------------------------------
def source_label(*, trino: bool) -> tuple[str, bool, str | None]:
    """返回 ``(source, degraded, reason)``。

    契约的 ``Meta.source`` 枚举里没有"直接扫 Iceberg"这一项。没部署 Trino 时
    我们确实是在直扫，所以标 ``CACHE`` 并置 ``degraded=true``——让调用方知道
    "这次结果对，但走的不是设计路径，别拿它做性能基线"。
    枚举补一个 ``ICEBERG`` 是待办的契约变更（见交接文档）。
    """

    if trino:
        return "TRINO", False, None
    return "CACHE", True, "未部署 Trino，直接扫描 Iceberg（结果正确，性能不具代表性）"


class EnvelopeBuilder:
    """Envelope 的唯一构造入口。用类只是为了给一组静态方法一个命名空间。"""

    @staticmethod
    def build(
        data: Any,
        *,
        request_id: str,
        source: str = "CACHE",
        degraded: bool = False,
        degrade_reason: str | None = None,
        approximate: bool = False,
        total: int | None = None,
        next_cursor: str | None = None,
        as_of: datetime | None = None,
        freshness_seconds: int = 0,
        currency: str | None = None,
        granularity_adjusted: bool | None = None,
    ) -> dict[str, Any]:
        meta: dict[str, Any] = {
            "asOf": (as_of or datetime.now(timezone.utc)).isoformat().replace("+00:00", "Z"),
            "freshnessSeconds": freshness_seconds,
            "source": source,
            "degraded": degraded,
            "degradeReason": degrade_reason,
            "approximate": approximate,
            "total": total,
            "nextCursor": next_cursor,
        }
        if currency is not None:
            meta["currency"] = currency
        if granularity_adjusted is not None:
            meta["granularityAdjusted"] = granularity_adjusted
        return {"code": "OK", "requestId": request_id, "data": data, "meta": meta}


def new_request_id() -> str:
    return uuid.uuid4().hex
