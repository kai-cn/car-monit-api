"""图片目录（``ctl.image_catalog``）的只读访问。

为什么媒体接口离不开它
----------------------
``media/keys.object_key()`` 生成的键是 ``<kind>/yyyy/MM/dd/HH/<id4>/<id>.jpg``——
**键里含事件时间的日期分区**。所以只给一个 ``mediaId`` 是推不出对象键的：
哈希只决定文件名，日期分区得查目录。这也是当初把 ``image_catalog`` 放进 ``ctl``
的原因（03 §4.6）。

没有目录就直接 503，不要"猜一个键再试"：猜错会 404，猜对但对象已被生命周期
转冷会返回一个立刻失效的 URL，两种都比明确报错难查。
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Protocol

from ..logging import get_logger

log = get_logger("lakehouse.media.catalog")


class MediaCatalogError(RuntimeError):
    """目录不可用（连不上库 / 表不存在）。"""


@dataclass(frozen=True)
class ImageRecord:
    image_id: str
    object_key: str
    bucket: str
    status: str
    content_type: str
    capture_time: Any = None
    retention_class: str = "R30"
    legal_hold: bool = False

    @property
    def available(self) -> bool:
        return self.status == "OK"


class ImageCatalog(Protocol):
    def lookup(self, image_id: str) -> ImageRecord | None: ...


class SqlImageCatalog:
    """读 ``ctl.image_catalog``。

    用 SQLAlchemy Core 而不是 ORM：只有一条 SELECT，ORM 的会话/身份映射在这里
    全是开销。连接串由 ``LAKEHOUSE_CTL_DSN`` 给（与后端同一套 DSN 风格）。
    """

    _SQL = (
        "SELECT image_id, object_key, bucket, status, content_type, capture_time, "
        "retention_class, legal_hold FROM ctl.image_catalog WHERE image_id = :image_id"
    )

    def __init__(self, dsn: str) -> None:
        from sqlalchemy import create_engine, text

        self._text = text
        # SQLite（本地联调/单测）用 SingletonThreadPool，不认 pool_size/max_overflow，
        # 传了直接 TypeError。生产是 PostgreSQL，连接池参数有意义；这里做一次
        # 兼容降级，避免"本地跑不起来、生产才正常"的反向坑。
        pool_kwargs = {"pool_pre_ping": True, "pool_size": 4, "max_overflow": 4}
        try:
            self.engine = create_engine(dsn, **pool_kwargs)
        except TypeError:
            self.engine = create_engine(dsn, pool_pre_ping=True)

    def lookup(self, image_id: str) -> ImageRecord | None:
        from sqlalchemy.exc import SQLAlchemyError

        try:
            with self.engine.connect() as conn:
                row = conn.execute(self._text(self._SQL), {"image_id": image_id}).first()
        except SQLAlchemyError as exc:
            raise MediaCatalogError(f"查 ctl.image_catalog 失败：{exc}") from exc
        if row is None:
            return None
        return ImageRecord(
            image_id=row[0],
            object_key=row[1],
            bucket=row[2],
            status=row[3],
            content_type=row[4],
            capture_time=row[5],
            retention_class=row[6],
            legal_hold=row[7],
        )


class InMemoryImageCatalog:
    """测试与本地联调用。生产不要用——它不会随生命周期任务更新。"""

    def __init__(self, records: dict[str, ImageRecord] | None = None) -> None:
        self._records = dict(records or {})

    def put(self, record: ImageRecord) -> None:
        self._records[record.image_id] = record

    def lookup(self, image_id: str) -> ImageRecord | None:
        return self._records.get(image_id)


def build_catalog(dsn: str) -> ImageCatalog | None:
    """按 DSN 建目录；空 DSN 返回 None（调用方据此 503）。"""

    if not dsn:
        return None
    try:
        return SqlImageCatalog(dsn)
    except Exception as exc:  # noqa: BLE001 - 建 engine 失败不该让服务起不来
        log.error("media.catalog.init_failed", extra={"error": str(exc)})
        return None
