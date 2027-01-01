"""Iceberg Catalog 装配。

生产用 REST Catalog（Iceberg REST / Nessie / JDBC 均可，只要实现 REST 协议），
本地与测试用 SqlCatalog + 本地文件仓库，不需要起 MinIO。
两者走同一套代码路径，避免"本地能跑、上线换一套"。
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

from pyiceberg.catalog import Catalog, load_catalog
from pyiceberg.catalog.memory import InMemoryCatalog
from pyiceberg.catalog.sql import SqlCatalog
from pyiceberg.table import Table

from .config import Config
from .logging import get_logger
from .schema import ensure_table

log = get_logger("lakehouse.catalog")


def build_catalog(cfg: Config) -> Catalog:
    c = cfg.catalog
    # S3 属性由 LAKEHOUSE_S3_* 统一生成，显式 LAKEHOUSE_CATALOG_PROPERTIES 覆盖；
    # 这样切换对象存储/客户端只需改环境变量，不需要在部署清单里重复维护 s3.*。
    props: dict[str, Any] = dict(cfg.catalog_properties())

    if c.kind == "sql":
        uri = c.uri
        if uri.startswith("sqlite:///"):
            path = uri.replace("sqlite:///", "", 1)
            Path(path).parent.mkdir(parents=True, exist_ok=True)
        warehouse = c.warehouse
        if warehouse.startswith("file://"):
            Path(warehouse.replace("file://", "", 1)).mkdir(parents=True, exist_ok=True)
        return SqlCatalog(c.name, uri=uri, warehouse=warehouse, **props)

    if c.kind == "in-memory":
        return InMemoryCatalog(c.name, **props)

    conf = {"type": c.kind, "uri": c.uri, "warehouse": c.warehouse, **props}
    return load_catalog(c.name, **conf)


def open_table(cfg: Config, catalog: Catalog | None = None, *, ensure: bool = True) -> Table:
    catalog = catalog or build_catalog(cfg)
    if ensure:
        return ensure_table(catalog, cfg)
    return catalog.load_table(cfg.identifier)


def table_name(table: Table) -> str:
    """`('bronze', 'bronze_raw_event')` → `bronze.bronze_raw_event`。"""

    name = table.name()
    if isinstance(name, tuple):
        return ".".join(str(part) for part in name)
    return str(name)


def table_summary(table: Table) -> dict[str, Any]:
    snapshot = table.current_snapshot()
    return {
        "identifier": table_name(table),
        "location": table.location(),
        "schemaId": table.schema().schema_id,
        "columns": len(table.schema().fields),
        "snapshots": len(table.snapshots()),
        "currentSnapshotId": snapshot.snapshot_id if snapshot else None,
        "properties": dict(table.properties),
    }
