"""Silver 标准化原语：质量标记、车牌、方向、坐标、金额。

这一层是"原始字段 → 标准字段"的唯一转换点，刻意做成**纯函数 + 常量表**，
因为下面三件事都要求同一输入永远得到同一输出：

1. **重跑幂等**（T-09 验收）：同一批 Bronze 行重跑两次，Silver 行内容必须逐字节一致。
   任何 `random`、`datetime.now()`、`set` 迭代顺序都会破坏这一点。
2. **对账可比**（T-15 验收）：对账按 `(source_system, business_date)` 比行数，并用
   `payloadHash` 抽样回查 Silver 是否取自"版本序最高的那一版"。如果映射不稳定，
   对账会报出无法归因的差异。
3. **Gold 可直接消费**：`quality_flags` 的取值就是 Gold 分列统计的维度，拼错一个
   标记，Gold 的"低置信车牌占比"就永远为 0。

质量标记分两级，沿用 `lakehouse.dq` 的语义（见 03 §9）：

- `error` 级（DQ-001/002/003/006）**不进 Silver**，在 `pipeline` 里拒收并计数；
- `warn` 级在本模块打标，写进 `quality_flags` 数组，供 Gold 与人工复核使用。

标记清单以 03 §8.1 为准。下面三个是**本轮新增的扩展标记**（§8.1 未列，但
不写就会丢信息，且都是数组元素，不影响既有消费方）：

- `SOURCE_VERSION_UNKNOWN`：同一 `event_id` 多次投递但来源不给版本号，
  只能按内容摘要确定性收敛，不能声称"最新"（见 ``converge``）；
- `DIRECTION_UNKNOWN`：02 §3.3 要求"方向未知 → UNKNOWN + 标记"，§8.1 漏列；
- `VERSION_CONFLICT`：同一 `event_id` 的多个投递版本号相同但内容不同，
  说明来源方版本管理有 bug，必须留痕，否则会被静默覆盖。
"""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from datetime import date, datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from typing import Any, Mapping

# ---------------------------------------------------------------------------
# 常量
# ---------------------------------------------------------------------------

SILVER_NAMESPACE = "lh_silver"
DIM_NAMESPACE = "lh_dim"
BRONZE_NAMESPACE = "bronze"
BRONZE_TABLE = "bronze_raw_event"

#: 算法版本写进每一行，便于"哪一版 Silver 逻辑产出了这行"可追溯。
ALGORITHM_VERSION = "silver-1.0.0"

UNKNOWN = "UNKNOWN"

# 03 §8.1 的十个标记
TIME_INVALID = "TIME_INVALID"
TIME_SKEW = "TIME_SKEW"
PLATE_INVALID = "PLATE_INVALID"
PLATE_LOW_CONF = "PLATE_LOW_CONF"
DIM_MISS = "DIM_MISS"
COORD_INVALID = "COORD_INVALID"
MEDIA_MISSING = "MEDIA_MISSING"
DUPLICATE = "DUPLICATE"
LATE = "LATE"
RECOMPUTED = "RECOMPUTED"

# 本轮扩展（见模块 docstring）
SOURCE_VERSION_UNKNOWN = "SOURCE_VERSION_UNKNOWN"
DIRECTION_UNKNOWN = "DIRECTION_UNKNOWN"
VERSION_CONFLICT = "VERSION_CONFLICT"

KNOWN_FLAGS: tuple[str, ...] = (
    TIME_INVALID,
    TIME_SKEW,
    PLATE_INVALID,
    PLATE_LOW_CONF,
    DIM_MISS,
    COORD_INVALID,
    MEDIA_MISSING,
    DUPLICATE,
    LATE,
    RECOMPUTED,
    SOURCE_VERSION_UNKNOWN,
    DIRECTION_UNKNOWN,
    VERSION_CONFLICT,
)

#: 平台时钟与事件时间的允许偏差；超过就标 `TIME_SKEW` 进人工复核（03 §8.1）。
MAX_SKEW_S = 3600
#: 超过这个迟到量标 `LATE`（02 §3.5：允许迟到 24 h）。
MAX_LATENESS_S = 24 * 3600
#: 车牌识别置信度低于此值标 `PLATE_LOW_CONF`（03 §8.1）。
LOW_CONFIDENCE = 80

#: 方向字典。源系统用数字码，语义由业务确认；这里集中一处，改字典不用翻映射代码。
TRAVEL_DIRECTION: dict[str, str] = {
    "0": "UP",
    "1": "DOWN",
    "2": "DOWN",
    "UP": "UP",
    "DOWN": "DOWN",
    "UNKNOWN": UNKNOWN,
}

PASSAGE_DIRECTION: dict[str, str] = {
    "0": "ENTRY",
    "1": "EXIT",
    "2": "EXIT",
    "3": "ENTRY",
    "ENTRY": "ENTRY",
    "EXIT": "EXIT",
    "NONE": "NONE",
    "UNKNOWN": UNKNOWN,
}

#: 车型字典（03 附录 A.1：`cartypecode` 9=轿车，未命中 OTHER）。
#: **待业务确认**：其余编码没有权威来源，宁可落到 OTHER 也不猜。
VEHICLE_TYPE_BY_CODE: dict[str, str] = {
    "1": "CAR",
    "2": "TRUCK",
    "3": "BUS",
    "9": "CAR",
    "CAR": "CAR",
    "TRUCK": "TRUCK",
    "BUS": "BUS",
    "OTHER": "OTHER",
}

#: 车牌颜色（03 §8 数据字典：0 未知/1 蓝/2 黄/3 黑/4 白/5 绿）。
PLATE_COLOR_BY_NAME: dict[str, int] = {
    "蓝": 1,
    "黄": 2,
    "黑": 3,
    "白": 4,
    "绿": 5,
}

_PROVINCE = "京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼"
# 省份汉字 + 发牌机关字母 + 4~6 位字母数字 + 可选后缀汉字（挂/学/警/港/澳）
_PLATE_RE = re.compile(rf"^[{_PROVINCE}][A-Z][A-Z0-9]{{4,6}}[挂学警港澳]?$")

_COORD_KEYS: dict[str, tuple[str, ...]] = {
    "lon": ("longitude", "lon", "lng", "gcjLon", "wgsLon", "经度"),
    "lat": ("latitude", "lat", "gcjLat", "wgsLat", "纬度"),
}

_TZ = timezone.utc


class SilverError(ValueError):
    """单行无法标准化。`code` 与 DQ 规则号对齐，便于把拒收原因反查到 03 §9。"""

    def __init__(self, code: str, message: str, detail: Mapping[str, Any] | None = None):
        self.code = code
        self.message = message
        self.detail = dict(detail or {})
        super().__init__(f"{code}: {message}")


@dataclass(frozen=True)
class QualityFlags:
    """有序、去重的标记集合。

    用 `tuple` 而不是 `set`：`quality_flags` 会落进 Parquet，重跑时集合迭代顺序
    不同就会写出"内容相同但字节不同"的行，幂等测试会红。
    """

    items: tuple[str, ...] = ()

    def add(self, *flags: str) -> "QualityFlags":
        merged = set(self.items)
        for flag in flags:
            if flag:
                merged.add(flag)
        return QualityFlags(tuple(sorted(merged)))

    def has(self, flag: str) -> bool:
        return flag in self.items

    def as_list(self) -> list[str]:
        return list(self.items)


# ---------------------------------------------------------------------------
# 时间
# ---------------------------------------------------------------------------


def to_naive_utc(value: datetime) -> datetime:
    """带时区的转 naive UTC；naive 视为已是 UTC（Bronze 的约定）。"""

    if value.tzinfo is None:
        return value
    return value.astimezone(_TZ).replace(tzinfo=None)


def business_date_of(event_time_utc: datetime, tz_name: str) -> date:
    """业务日按来源时区切。

    不能直接 `event_time.date()`：`2026-12-31T16:30Z` 在 Asia/Shanghai 已经是
    2027-01-01，按 UTC 切会把跨年流水记到上一年，Gold 的年度口径直接错。
    """

    from zoneinfo import ZoneInfo

    try:
        zone = ZoneInfo(tz_name)
    except Exception:  # noqa: BLE001 - 时区库缺失时退回 +08:00
        from datetime import timedelta

        zone = timezone(timedelta(hours=8))
    return event_time_utc.replace(tzinfo=_TZ).astimezone(zone).date()


# ---------------------------------------------------------------------------
# 车牌
# ---------------------------------------------------------------------------


def _halfwidth(text: str) -> str:
    """全角字母数字转半角；车牌照相机与 ODS 表两种宽度都存在。"""

    out = []
    for ch in unicodedata.normalize("NFKC", text):
        out.append(ch)
    return "".join(out)


def normalize_plate(raw: Any) -> str | None:
    """车牌规范化；无法规范化返回 None（**不丢行**，由调用方打 `PLATE_INVALID`）。

    反例（都真实出现过）：
    - `"赣B·21E85"` 中间带间隔号 —— 不去掉就 HMAC 出另一个 token，同一辆车被算成两辆；
    - `"赣ｂ21e85"` 全角小写 —— 不归一就永远匹配不上维度；
    - `"无牌"` / `"--"` —— 占位符不是车牌，硬转 token 会污染车牌基数。
    """

    if raw is None:
        return None
    text = _halfwidth(str(raw)).strip()
    if not text:
        return None
    for sep in (" ", "\u3000", "·", "•", ".", "-", "_", "\t"):
        text = text.replace(sep, "")
    text = text.upper()
    if not _PLATE_RE.match(text):
        return None
    return text


def mask_plate(core: str | None) -> str | None:
    """脱敏展示值：保留省份+发牌机关与末两位，中间固定三颗星（03 §8 示例 `赣A***45`）。"""

    if not core:
        return None
    if len(core) <= 4:
        return core[0] + "***"
    return f"{core[:2]}***{core[-2:]}"


def plate_color_code(value: Any) -> int:
    """颜色码：数字原值、中文名映射、空为 0（未知）。"""

    if value is None or value == "":
        return 0
    if isinstance(value, bool):
        return 0
    if isinstance(value, (int, float)):
        try:
            return int(value)
        except (TypeError, ValueError):
            return 0
    text = str(value).strip()
    if not text:
        return 0
    if text.isdigit():
        return int(text)
    return PLATE_COLOR_BY_NAME.get(text, 0)


def split_plate_color_suffix(raw: Any) -> tuple[str | None, int]:
    """`plate_core_color_suffix` 格式：颜色码拼在车牌尾部，如 `赣B21E85_1`。

    FeeRecord 用这个格式（注册表 `plate.format`）。**不能**把 `_1` 当成车牌的一部分
    去做 HMAC，否则收费与门架两个来源的同一辆车永远对不上。
    """

    if raw is None:
        return None, 0
    text = str(raw).strip()
    if not text:
        return None, 0
    for sep in ("_", "#", "|"):
        if sep in text:
            core, _, suffix = text.rpartition(sep)
            return core, plate_color_code(suffix)
    return text, 0


# ---------------------------------------------------------------------------
# 方向 / 车型 / 坐标 / 金额
# ---------------------------------------------------------------------------


def travel_direction(value: Any) -> str:
    if value is None or value == "":
        return UNKNOWN
    return TRAVEL_DIRECTION.get(str(value).strip().upper(), UNKNOWN)


def passage_direction(value: Any, default: str = UNKNOWN) -> str:
    if value is None or value == "":
        return default
    return PASSAGE_DIRECTION.get(str(value).strip().upper(), default)


def vehicle_type(value: Any) -> str:
    if value is None or value == "":
        return "OTHER"
    return VEHICLE_TYPE_BY_CODE.get(str(value).strip().upper(), "OTHER")


def coordinate(payload: Mapping[str, Any]) -> tuple[float, float] | None:
    """取经纬度；越界返回 None（调用方打 `COORD_INVALID`，03 §3.3）。"""

    lon = _first_number(payload, _COORD_KEYS["lon"])
    lat = _first_number(payload, _COORD_KEYS["lat"])
    if lon is None or lat is None:
        return None
    if not (-180.0 <= lon <= 180.0 and -90.0 <= lat <= 90.0):
        return None
    return lon, lat


def _first_number(payload: Mapping[str, Any], keys: tuple[str, ...]) -> float | None:
    for key in keys:
        value = payload.get(key)
        if value is None or value == "":
            continue
        try:
            return float(value)
        except (TypeError, ValueError):
            continue
    return None


def to_decimal(value: Any, *, scale: int = 6) -> Decimal | None:
    """转 Decimal 并按 scale 量化；非数字返回 None。"""

    if value is None or value == "" or isinstance(value, bool):
        return None
    try:
        number = Decimal(str(value))
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite():
        return None
    quant = Decimal(1).scaleb(-scale)
    return number.quantize(quant, rounding=ROUND_HALF_UP)


def to_fen(value: Any) -> int | None:
    """元 → 分，四舍五入（03 附录 A.2）。

    用 `Decimal(str(value))` 而不是 `round(float * 100)`：`19.99 * 100` 在二进制
    浮点下是 `1998.9999999999998`，`round()` 会给出 1999 而 `int()` 给出 1998，
    金额差 1 分在对账里是"对不上"而不是"舍入"。
    """

    if value is None or value == "" or isinstance(value, bool):
        return None
    try:
        amount = Decimal(str(value))
    except (InvalidOperation, ValueError):
        return None
    if not amount.is_finite():
        return None
    return int((amount * 100).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def to_int(value: Any) -> int | None:
    if value is None or value == "" or isinstance(value, bool):
        return None
    try:
        return int(Decimal(str(value)))
    except (InvalidOperation, ValueError, TypeError):
        return None


def to_float(value: Any) -> float | None:
    if value is None or value == "" or isinstance(value, bool):
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def to_smallint(value: Any, *, low: int = 0, high: int = 32767) -> int | None:
    number = to_int(value)
    if number is None or not (low <= number <= high):
        return None
    return number


# ---------------------------------------------------------------------------
# 媒体
# ---------------------------------------------------------------------------


def media_id(value: Any) -> str | None:
    """图片路径 → 媒体 ID（03 附录 A.1：媒体服务映射，**不存 URL**）。

    存 URL 的后果不是"占空间"，而是：① 桶名/域名一换，历史行全部失效；
    ② 图片 URL 常带签名串，等于把访问凭证写进湖仓。
    """

    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    text = text.split("?", 1)[0].split("#", 1)[0]
    text = text.replace("\\", "/")
    name = text.rsplit("/", 1)[-1]
    return name or None


# ---------------------------------------------------------------------------
# 取值
# ---------------------------------------------------------------------------


def first(payload: Mapping[str, Any], *keys: str) -> Any:
    """按优先级取第一个非空字段。返回原始值（可能是 0 / False）。"""

    for key in keys:
        if key not in payload:
            continue
        value = payload[key]
        if value is None:
            continue
        if isinstance(value, str) and not value.strip():
            continue
        return value
    return None


def text_of(value: Any) -> str | None:
    if value is None:
        return None
    text = str(value).strip()
    return text or None
