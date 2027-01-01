"""命令行入口。

     lakehouse bootstrap     建表 / 校验表结构
     lakehouse s3-init       初始化 S3 兼容对象存储的 bucket（warehouse / media）
     lakehouse ingest        Kafka → Bronze 常驻采集
     lakehouse silver        Bronze → Silver 物化（含设备日可用性与维度刷新）
     lakehouse serve         只跑运维 API
     lakehouse export        导出任务运维：list / approve / recover / sweep
     lakehouse maintain      快照过期 / 孤儿清理 / 小文件合并（默认 dry-run）
     lakehouse reconcile     位点与行数对账（bronze / silver / all）
     lakehouse gold          Silver → Gold 物化（9 主题）
     lakehouse dualrun       双跑比对：重算 Gold 与表里已存的数比
     lakehouse sample        生成可重放的样本 JSONL
     lakehouse doctor        启动前自检（配置/契约/表/密钥）
     lakehouse config        打印脱敏配置

退出码：0 成功，1 业务失败（对账有缺口、提交失败），2 配置/参数错误，
3 部分主题 DEGRADED（缺输入，未覆盖旧数据——不是失败，但也不能算成功）。
"""

from __future__ import annotations

import argparse
import json
import signal
import sys
import threading
import time
from datetime import date, timedelta
from pathlib import Path
from typing import Any, Sequence

from . import jcs
from .api import ServiceContext, create_app
from .catalog import build_catalog, open_table, table_summary
from .config import Config, ConfigError
from .crypto import CryptoError, PlateTokenizer, PayloadProtector
from .dedupe import DedupeCache
from .dlq import from_env as build_dlq
from .envelope import ContractValidator
from .logging import get_logger, setup_logging
from .maintenance import (
    MaintenanceError,
    compact_partition,
    compaction_plan,
    expire_snapshots,
    plan_snapshots,
    remove_orphans,
)
from . import offsets as offsets_mod
from .metrics import Metrics
from .pipeline import IngestPipeline, seed_dedupe
from .reconcile import reconcile
from .registry import RegistryError, load_registry, default_contracts_dir
from .silver.pipeline import SilverPipeline
from .sources import KafkaSource, ReplaySource, Source
from .writer import BronzeWriter, WriteFailed

log = get_logger("lakehouse.cli")


def _add_common(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--log-level", default=None, help="DEBUG/INFO/WARN/ERROR")
    parser.add_argument("--log-format", default=None, choices=["json", "text"])


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="lakehouse", description="湖仓基座服务")
    sub = parser.add_subparsers(dest="command", required=True)

    p_boot = sub.add_parser("bootstrap", help="建表或校验既有表结构")
    _add_common(p_boot)
    p_boot.add_argument("--print-schema", action="store_true")

    p_s3 = sub.add_parser("s3-init", help="初始化 S3 兼容对象存储 bucket（warehouse/media）")
    _add_common(p_s3)

    p_ingest = sub.add_parser("ingest", help="Kafka → Bronze 采集")
    _add_common(p_ingest)
    p_ingest.add_argument("--replay", help="用 JSONL 重放代替 Kafka（本地/联调）")
    p_ingest.add_argument("--max-batches", type=int, default=None)
    p_ingest.add_argument("--idle-timeout", type=float, default=None, help="空闲多少秒后退出")
    p_ingest.add_argument("--with-api", action="store_true", help="同进程起运维 API（仅 dev）")
    p_ingest.add_argument("--no-seed", action="store_true", help="跳过去重缓存回填")
    p_ingest.add_argument(
        "--seek-earliest",
        action="store_true",
        help="忽略快照里的位点，从 auto.offset.reset 重新消费（仅补数/演练用）",
    )

    p_serve = sub.add_parser("serve", help="只跑运维 API")
    _add_common(p_serve)

    p_export = sub.add_parser("export", help="T-17 导出任务运维（审批/列表/回收）")
    _add_common(p_export)
    p_export.add_argument(
        "action",
        choices=["list", "approve", "recover", "sweep"],
        help="list=列任务；approve=放行待审批；recover=回收僵死；sweep=回收过期",
    )
    p_export.add_argument("--task", default="", help="approve 用的 taskId")
    p_export.add_argument("--stale-minutes", type=int, default=15)
    p_export.add_argument("--out", help="输出文件")

    p_maint = sub.add_parser("maintain", help="表维护")
    _add_common(p_maint)
    p_maint.add_argument("--expire-days", type=int, default=None, help="过期早于 N 天的快照")
    p_maint.add_argument("--retain-last", type=int, default=5)
    p_maint.add_argument("--orphans", action="store_true", help="扫描孤儿文件")
    p_maint.add_argument("--orphan-min-age-days", type=int, default=7)
    p_maint.add_argument("--plan-compaction", action="store_true")
    p_maint.add_argument("--compact-day", help="合并指定业务日分区 YYYY-MM-DD")
    p_maint.add_argument("--min-files", type=int, default=4)
    p_maint.add_argument("--execute", action="store_true", help="真正执行（默认只出计划）")
    p_maint.add_argument("--exclusive", action="store_true", help="确认已暂停写入（合并必需）")
    p_maint.add_argument("--out", help="把结果写到文件")

    p_rec = sub.add_parser("reconcile", help="位点/行数对账")
    _add_common(p_rec)
    p_rec.add_argument("--start", required=True, help="起始业务日 YYYY-MM-DD")
    p_rec.add_argument("--end", default=None, help="结束业务日，默认同 start")
    p_rec.add_argument("--topics", default="", help="逗号分隔")
    p_rec.add_argument("--max-rows", type=int, default=20_000_000)
    p_rec.add_argument(
        "--scope",
        default="bronze",
        choices=["bronze", "silver", "all"],
        help="bronze=位点连续性；silver=Bronze↔Silver 覆盖；all=两段都跑",
    )
    p_rec.add_argument("--out", help="输出文件（.json/.md）")

    p_silver = sub.add_parser("silver", help="Bronze → Silver 物化")
    _add_common(p_silver)
    p_silver.add_argument("--date", required=True, help="业务日 YYYY-MM-DD（上海时区）")
    p_silver.add_argument(
        "--skip-availability", action="store_true", help="不派生设备日可用性"
    )
    p_silver.add_argument("--skip-dims", action="store_true", help="不读/不刷新维度 SCD2")
    p_silver.add_argument(
        "--limit", type=int, default=0, help="只处理前 N 行 Bronze（0=全量；压测/内存受限时用）"
    )
    p_silver.add_argument("--out", help="把结果写到文件")

    p_gold = sub.add_parser("gold", help="Silver → Gold 物化（9 主题）")
    _add_common(p_gold)
    p_gold.add_argument("--date", required=True, help="业务日 YYYY-MM-DD（上海时区）")
    p_gold.add_argument("--theme", default="", help="逗号分隔的主题表名，默认全部 9 张")
    p_gold.add_argument(
        "--epoch",
        type=int,
        default=None,
        help="leader epoch（单写入者 fencing）；离线重算不传",
    )
    p_gold.add_argument("--out", help="把结果写到文件")

    p_sr = sub.add_parser("starrocks", help="Gold → StarRocks 物化（Stream Load）")
    _add_common(p_sr)
    p_sr.add_argument("--date", help="业务日 YYYY-MM-DD（上海时区）；与 --since 二选一")
    p_sr.add_argument("--since", help="区间起始日（含），配 --until 用")
    p_sr.add_argument("--until", help="区间结束日（含）")
    p_sr.add_argument("--table", default="", help="逗号分隔的 Gold 表名，默认全部 9 张")
    p_sr.add_argument("--dry-run", action="store_true", help="只算 payload 与 label，不发请求")
    p_sr.add_argument("--force", action="store_true", help="忽略水位，按 label 去重重投")
    p_sr.add_argument("--ddl", action="store_true", help="只打印 lh_gold 建表语句，不写数")
    p_sr.add_argument("--out", help="把结果写到文件")

    p_dual = sub.add_parser("dualrun", help="双跑比对：重算 Gold 与表里已存的数比")
    _add_common(p_dual)
    p_dual.add_argument("--date", help="业务日 YYYY-MM-DD（上海时区），单日模式")
    p_dual.add_argument("--start", help="区间起始日，定时化模式（配 --end 用）")
    p_dual.add_argument("--end", help="区间结束日（含）")
    p_dual.add_argument(
        "--skip-errors",
        action="store_true",
        help="区间模式下某天重算异常时跳过继续（仍计入失败）",
    )
    p_dual.add_argument(
        "--theme",
        default="",
        help="逗号分隔的主题表名，默认全部 9 张",
    )
    p_dual.add_argument("--samples", type=int, default=20, help="每格最多保留几条差异样本")
    p_dual.add_argument("--out", help="输出文件（.json/.md）")

    p_sample = sub.add_parser("sample", help="生成样本 JSONL")
    _add_common(p_sample)
    p_sample.add_argument("--out", required=True)
    p_sample.add_argument("--per-source", type=int, default=2)
    p_sample.add_argument(
        "--duplicates",
        type=int,
        default=0,
        help="同一事件额外投递 N 次（新位点；按契约不算重复，只用于验证下游 eventId 去重）",
    )

    p_doc = sub.add_parser("doctor", help="启动前自检")
    _add_common(p_doc)

    p_cfg = sub.add_parser("config", help="打印脱敏配置")
    _add_common(p_cfg)
    return parser


# ----------------------------------------------------------------------
def _cfg(args: argparse.Namespace) -> Config:
    cfg = Config.load()
    if args.log_level:
        cfg = cfg.with_overrides(log_level=args.log_level.upper())
    if args.log_format:
        cfg = cfg.with_overrides(log_format=args.log_format)
    return cfg


def _service_parts(cfg: Config) -> tuple[Any, Any, Metrics, Any, ContractValidator]:
    catalog = build_catalog(cfg)
    table = open_table(cfg, catalog)
    metrics = Metrics()
    registry = load_registry(cfg.registry_path or None)
    validator = ContractValidator(cfg.contracts_dir or None, registry)
    return catalog, table, metrics, registry, validator


def _s3_warehouse_settings(cfg: Config) -> tuple[Any, str] | None:
    """若 warehouse 是 s3:// 则返回 (S3Settings, bucket)；否则 None。

    单独抽出来是为了让 bootstrap / s3-init / doctor 共用同一套 bucket 解析，
    避免一个入口用 ``s3://bucket/path`` 里的 bucket、另一个入口误用 LAKEHOUSE_S3_BUCKET。
    """

    warehouse = (cfg.catalog.warehouse or "").strip()
    if not warehouse.startswith(("s3://", "s3a://", "s3n://")):
        return None
    from dataclasses import replace

    from .storage.s3 import extract_bucket_from_uri

    bucket = extract_bucket_from_uri(warehouse)
    return replace(cfg.s3, bucket=bucket), bucket


def _media_s3_settings_from_env(cfg: Config) -> tuple[Any, str] | None:
    """媒体存储沿用 LAKEHOUSE_MEDIA_* 四个变量（兼容既有部署），客户端实现按
    LAKEHOUSE_MEDIA_CLIENT > LAKEHOUSE_S3_CLIENT > boto3 的顺序选择。
    """

    import os
    from dataclasses import replace

    endpoint = os.environ.get("LAKEHOUSE_MEDIA_ENDPOINT", "").strip()
    bucket = os.environ.get("LAKEHOUSE_MEDIA_BUCKET", "").strip()
    access = os.environ.get("LAKEHOUSE_MEDIA_ACCESS_KEY", "").strip()
    secret = os.environ.get("LAKEHOUSE_MEDIA_SECRET_KEY", "").strip()
    if not (endpoint and bucket and access and secret):
        return None
    client = (
        os.environ.get("LAKEHOUSE_MEDIA_CLIENT", "").strip()
        or os.environ.get("LAKEHOUSE_S3_CLIENT", "").strip()
        or cfg.s3.client
        or "boto3"
    ).lower()
    region = os.environ.get("LAKEHOUSE_MEDIA_REGION", "").strip() or cfg.s3.region
    settings = replace(
        cfg.s3,
        endpoint=endpoint,
        bucket=bucket,
        access_key=access,
        secret_key=secret,
        region=region,
        client=client,
    )
    return settings, bucket


def _ensure_configured_buckets(cfg: Config, *, include_media: bool) -> list[dict[str, str]]:
    """确保 warehouse/media 所需 bucket 存在；返回已确保的 bucket 清单。"""

    from .storage.s3 import create_s3_client

    ensured: list[dict[str, str]] = []
    warehouse = _s3_warehouse_settings(cfg)
    if warehouse is not None:
        settings, bucket = warehouse
        create_s3_client(settings).ensure_bucket()
        ensured.append(
            {"name": "warehouse", "bucket": bucket, "endpoint": settings.endpoint, "client": settings.client}
        )
    if include_media:
        media = _media_s3_settings_from_env(cfg)
        if media is not None:
            settings, bucket = media
            create_s3_client(settings).ensure_bucket()
            ensured.append(
                {"name": "media", "bucket": bucket, "endpoint": settings.endpoint, "client": settings.client}
            )
    return ensured


def cmd_s3_init(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    ensured = _ensure_configured_buckets(cfg, include_media=True)
    print(json.dumps({"ok": True, "buckets": ensured}, ensure_ascii=False, indent=2))
    return 0


def cmd_bootstrap(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    # S3 warehouse 下 Iceberg REST/PyIceberg 都不会自动建桶；boot 前幂等 ensure 一次，
    # 让 initContainer 只跑 bootstrap 也能工作（s3-init 仍可单独用于等待对象存储就绪）。
    if _s3_warehouse_settings(cfg) is not None:
        # 媒体 bucket 一并 ensure：kind/Compose 的 bootstrap initContainer 是唯一
        # 带齐 S3/媒体凭据的启动步骤，避免 /media/* 签出 404 URL。
        ensured = _ensure_configured_buckets(cfg, include_media=True)
        log.info(
            "已确保 S3 bucket 存在",
            extra={"buckets": [f"{x['name']}:{x['bucket']}" for x in ensured]},
        )
    catalog, table, _, registry, validator = _service_parts(cfg)
    summary = table_summary(table)
    print(json.dumps({"ok": True, "table": summary, "registrySources": len(registry)}, ensure_ascii=False, indent=2))
    if args.print_schema:
        from . import schema as schema_mod

        print(json.dumps(schema_mod.describe(), ensure_ascii=False, indent=2))
    return 0


def cmd_ingest(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    _, table, metrics, registry, validator = _service_parts(cfg)

    protector = PayloadProtector.from_config(cfg.crypto)
    tokenizer = PlateTokenizer.from_config(cfg.crypto)
    if not tokenizer.enabled:
        log.warning("未配置车牌 HMAC 密钥，plate_token 将为空（生产环境配置校验会拒绝启动）")

    source: Source
    if args.replay:
        source = ReplaySource.from_jsonl(args.replay)
        log.info("使用 JSONL 重放源", extra={"path": args.replay})
    else:
        source = KafkaSource(cfg.kafka, topics=[cfg.kafka.topic])

    dedupe = DedupeCache(max_entries=cfg.dedupe.max_entries, ttl_s=cfg.dedupe.ttl_s)
    if not args.no_seed:
        started = time.time()
        seeded = seed_dedupe(table, dedupe, cfg.dedupe.seed_days)
        log.info(
            "去重缓存已回填",
            extra={"entries": seeded, "days": cfg.dedupe.seed_days, "elapsedS": round(time.time() - started, 2)},
        )

    recovered = {} if args.seek_earliest else offsets_mod.offsets_from_table(table)
    if recovered:
        log.info("从 Iceberg 快照恢复位点", extra={"partitions": len(recovered)})
        source.seek(recovered)
    elif args.seek_earliest:
        log.warning("忽略快照位点，按 auto.offset.reset 重新消费（会产生重复行）")

    dlq = build_dlq(cfg.dlq_path, cfg.dlq_topic, cfg.kafka.bootstrap)
    writer = BronzeWriter(table, cfg.writer, metrics=metrics)
    pipeline = IngestPipeline(
        cfg,
        source=source,
        writer=writer,
        registry=registry,
        validator=validator,
        dedupe=dedupe,
        dlq=dlq,
        metrics=metrics,
        protector=protector,
        tokenizer=tokenizer,
    )

    api_server = None
    if args.with_api:
        api_server = _start_api_thread(cfg, table, metrics, registry, validator, pipeline)

    def _stop(signum: int, _frame: Any) -> None:
        log.info("收到退出信号，准备收尾", extra={"signal": signum})
        pipeline.stop()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    try:
        stats = pipeline.run(max_batches=args.max_batches, idle_timeout_s=args.idle_timeout)
    except WriteFailed as exc:
        log.error("写入失败，进程退出（位点未提交，重启后会重放）", extra={"error": str(exc)})
        return 1
    finally:
        pipeline.close()
        if api_server is not None:
            api_server.should_exit = True

    print(json.dumps({"ok": True, "stats": stats.as_dict(), "dedupe": dedupe.stats()}, ensure_ascii=False, indent=2))
    return 0


def _start_api_thread(
    cfg: Config,
    table: Any,
    metrics: Metrics,
    registry: Any,
    validator: ContractValidator,
    pipeline: IngestPipeline,
) -> Any:
    import uvicorn

    ctx = ServiceContext(
        cfg=cfg,
        catalog=build_catalog(cfg),
        table=table,
        metrics=metrics,
        registry=registry,
        validator=validator,
        stats=lambda: pipeline.stats.as_dict(),
        **_export_ctx_kwargs(cfg),
        # 与 cmd_serve 保持一致：ingest 带 --api 时也要能签媒体 URL，
        # 否则同一份配置在两种启动方式下行为不同（serve 200 / ingest 503）。
        **_media_ctx_kwargs(),
    )
    app = create_app(ctx)
    config = uvicorn.Config(app, host=cfg.api.host, port=cfg.api.port, log_level="warning")
    server = uvicorn.Server(config)
    thread = threading.Thread(target=server.run, name="lakehouse-api", daemon=True)
    thread.start()
    log.info("运维 API 已启动", extra={"host": cfg.api.host, "port": cfg.api.port})
    return server


def cmd_export(args: argparse.Namespace) -> int:
    """导出任务运维。审批/回收是低危操作，但会改任务状态，所以放在 CLI 而非 GET 请求里。"""

    from .trino import TaskNotFound, TaskStateError, render_task_table
    from .trino.api import build_export_service

    cfg = _cfg(args)
    service = build_export_service(cfg, cfg.state_dir)
    if service is None:
        print("导出未启用（LAKEHOUSE_EXPORT_ENABLED=false）", file=sys.stderr)
        return 2

    payload: dict[str, Any] = {"action": args.action}
    if args.action == "list":
        tasks = service.all()
        print(render_task_table(tasks))
        payload["tasks"] = [t.as_api() for t in tasks]
    elif args.action == "approve":
        if not args.task:
            print("approve 需要 --task <taskId>", file=sys.stderr)
            return 2
        try:
            task = service.approve(args.task)
        except (TaskNotFound, TaskStateError) as exc:
            print(f"审批失败：{exc}", file=sys.stderr)
            return 1
        print(render_task_table([task]))
        payload["task"] = task.as_api()
    elif args.action == "recover":
        ids = service.recover_stale(stale_minutes=args.stale_minutes)
        payload["recovered"] = ids
        print(f"回收僵死任务 {len(ids)} 个：{ids}")
    else:  # sweep
        ids = service.expire_due()
        payload["expired"] = ids
        print(f"回收过期导出物 {len(ids)} 个：{ids}")

    if args.out:
        Path(args.out).write_text(
            json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    return 0


def _export_ctx_kwargs(cfg: Config) -> dict[str, Any]:
    """T-17：把导出服务接进运维 API；未启用时返回空字典（不挂路由）。"""

    from .trino.api import build_export_service

    service = build_export_service(cfg, cfg.state_dir)
    if service is None:
        return {}
    return {
        "export_service": service,
        "export_approval_tokens": cfg.export.approval_set,
        "trino_available": cfg.export.trino_available,
    }


def _media_ctx_kwargs() -> dict[str, Any]:
    """媒体查询的两个依赖：图片目录（ctl）与对象存储。

    任一缺失都不阻止服务启动——对应接口返回 503 并写明缺哪个，
    比整个服务起不来好：归档与运维接口还能用。
    """

    import os

    from .media import catalog as media_catalog

    kwargs: dict[str, Any] = {}

    cat = media_catalog.build_catalog(os.environ.get("LAKEHOUSE_CTL_DSN", ""))
    if cat is not None:
        kwargs["media_catalog"] = cat

    endpoint = os.environ.get("LAKEHOUSE_MEDIA_ENDPOINT", "")
    bucket = os.environ.get("LAKEHOUSE_MEDIA_BUCKET", "")
    access = os.environ.get("LAKEHOUSE_MEDIA_ACCESS_KEY", "")
    secret = os.environ.get("LAKEHOUSE_MEDIA_SECRET_KEY", "")
    if endpoint and bucket and access and secret:
        # 导入放在分支内：S3 客户端实现可能依赖未安装的可选包（boto3/minio），
        # 没装时只让 /media/* 返回 503，而不是让 cmd_serve / cmd_ingest 启动阶段崩掉。
        try:
            from .media.store_s3 import S3MediaStore

            # 客户端实现可切换：LAKEHOUSE_MEDIA_CLIENT > LAKEHOUSE_S3_CLIENT > boto3
            client_name = (
                os.environ.get("LAKEHOUSE_MEDIA_CLIENT", "").strip()
                or os.environ.get("LAKEHOUSE_S3_CLIENT", "").strip()
                or "boto3"
            ).lower()
            region = os.environ.get("LAKEHOUSE_MEDIA_REGION", "").strip() or "us-east-1"
            kwargs["media_store"] = S3MediaStore(
                endpoint, bucket, access, secret, region=region, client_name=client_name
            )
        except ImportError as exc:
            log.warning(
                "媒体存储依赖缺失（S3 客户端 SDK 未安装），/media/* 将返回 503",
                extra={"error": str(exc)},
            )
        except Exception as exc:  # noqa: BLE001 - 参数错也不该阻止启动
            log.warning("媒体存储初始化失败，/media/* 将返回 503", extra={"error": str(exc)})
    return kwargs


def cmd_serve(args: argparse.Namespace) -> int:
    import uvicorn

    cfg = _cfg(args)
    catalog, table, metrics, registry, validator = _service_parts(cfg)
    if not cfg.api.token:
        log.warning("未配置 LAKEHOUSE_API_TOKEN，管理接口无鉴权（仅限 dev）")
    ctx = ServiceContext(
        cfg=cfg,
        catalog=catalog,
        table=table,
        metrics=metrics,
        registry=registry,
        validator=validator,
        **_export_ctx_kwargs(cfg),
        **_media_ctx_kwargs(),
    )
    app = create_app(ctx)
    uvicorn.run(app, host=cfg.api.host, port=cfg.api.port, log_level="info")
    return 0


def cmd_maintain(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    _, table, _, _, _ = _service_parts(cfg)
    result: dict[str, Any] = {"table": cfg.fqn, "execute": bool(args.execute)}

    if args.expire_days is not None:
        result["snapshots"] = expire_snapshots(
            table,
            older_than_days=args.expire_days,
            retain_last=args.retain_last,
            execute=args.execute,
        )
    else:
        result["snapshots"] = plan_snapshots(
            table, older_than_days=30, retain_last=args.retain_last
        ).as_dict()

    if args.orphans:
        orphans = remove_orphans(
            table, min_age_days=args.orphan_min_age_days, execute=args.execute
        )
        if not args.execute:
            orphans["orphans"] = orphans["orphans"][:50]
        result["orphans"] = orphans

    if args.plan_compaction:
        result["compaction"] = compaction_plan(table, min_files=args.min_files)

    if args.compact_day:
        day = date.fromisoformat(args.compact_day)
        result["compact"] = compact_partition(
            table, day=day, execute=args.execute, exclusive=args.exclusive
        )

    text = json.dumps(result, ensure_ascii=False, indent=2, default=str)
    if args.out:
        Path(args.out).write_text(text + "\n", encoding="utf-8")
        print(f"已写入 {args.out}")
    else:
        print(text)
    return 0


def cmd_silver(args: argparse.Namespace) -> int:
    """Bronze → Silver 物化 + 设备日可用性 + 维度 SCD2 刷新。

    顺序不能反：先建维度表并读快照（本次物化要用它补 `org_code`/坐标），
    再物化事实，最后用**本日事实**播种维度（新出现的门架/收费站进维度）。
    先播种再物化会让当天新出现的设施在维度里"提前生效"，历史分区被重算时
    会拿到未来版本。
    """

    cfg = _cfg(args)
    catalog, table, _, registry, _ = _service_parts(cfg)
    day = date.fromisoformat(args.date)

    tokenizer = PlateTokenizer.from_config(cfg.crypto)
    protector = PayloadProtector.from_config(cfg.crypto)

    dim_store = None
    snapshot = None
    if not args.skip_dims:
        from .silver.dims import DimensionStore

        dim_store = DimensionStore(catalog)
        dim_store.ensure()
        snapshot = dim_store.snapshot()

    pipeline = SilverPipeline(
        catalog,
        registry=registry,
        protector=protector,
        tokenizer=tokenizer,
        dimensions=snapshot,
        bronze_table=table,
    )
    # 可用性派生要读 dwd_device_status：当天没有状态流水时物化不会建这张表，
    # 后面就会以「表不存在」失败。先把 14 张表建齐（幂等）。
    from .silver.tables import ensure_silver_tables

    ensure_silver_tables(catalog)

    result = pipeline.run(business_date=day, limit=args.limit or None)

    payload: dict[str, Any] = {"silver": result.as_dict()}

    if not args.skip_availability:
        from .silver import availability

        payload["availability"] = availability.materialize(
            catalog, business_date=day
        ).as_dict()

    if dim_store is not None:
        fact_tables = {
            name: catalog.load_table(f"lh_silver.{name}")
            for name in _silver_tables_present(catalog)
        }
        refreshed = dim_store.refresh_from_facts(fact_tables, business_date=day)
        payload["dimensions"] = {
            dim: {
                "inserted": res.inserted,
                "closed": res.closed,
                "unchanged": res.unchanged,
                "conflicts": res.conflicts,
                "totalRows": res.total_rows,
            }
            for dim, res in refreshed.items()
        }

    text = json.dumps(payload, ensure_ascii=False, indent=2, default=str)
    if args.out:
        Path(args.out).write_text(text + "\n", encoding="utf-8")
        print(f"已写入 {args.out}")
    else:
        print(text)
    return 0 if result.ok else 1


def _silver_tables_present(catalog: Any) -> list[str]:
    """`lh_silver` 下实际存在的表名（不猜：缺表就让 refresh 跳过）。"""

    from pyiceberg.exceptions import NoSuchTableError

    from .silver.tables import TABLES

    present: list[str] = []
    for name in TABLES:
        try:
            catalog.load_table(f"lh_silver.{name}")
        except NoSuchTableError:
            continue
        present.append(name)
    return present


def cmd_reconcile(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    _, table, metrics, _, _ = _service_parts(cfg)
    start = date.fromisoformat(args.start)
    end = date.fromisoformat(args.end) if args.end else start
    topics = [t for t in args.topics.split(",") if t] or None

    sections: list[str] = []
    ok = True

    if args.scope in ("bronze", "all"):
        report = reconcile(table, start, end, topics=topics, max_rows=args.max_rows)
        metrics.reconcile_runs.labels(result="ok" if report.ok else "gap").inc()
        sections.append(report.to_markdown())
        ok = ok and report.ok

    if args.scope in ("silver", "all"):
        from .silver.reconcile import reconcile_silver

        silver_report = reconcile_silver(
            table,
            catalog=build_catalog(cfg),
            start=start,
            end=end,
        )
        sections.append(silver_report.to_markdown())
        ok = ok and silver_report.ok

    text = "\n".join(sections)
    if args.out:
        path = Path(args.out)
        if path.suffix == ".json":
            path.write_text(
                json.dumps({"ok": ok, "sections": sections}, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
        else:
            path.write_text(text, encoding="utf-8")
        print(f"已写入 {path}")
    else:
        print(text)
    return 0 if ok else 1


def cmd_gold(args: argparse.Namespace) -> int:
    """物化一个业务日的 Gold。

    退出码三档，因为"没算出来"有两种截然不同的原因：

    - ``0``：全部主题 ``WRITTEN``（算出了行）或 ``EMPTY``（输入齐全、当天确实没事件）；
    - ``3``：有主题 ``DEGRADED``——缺输入，该表**没写也没删**，旧数据还在。
      这不是失败：调度器不该因为"轨迹表还没人写"就整轮重试。但它也绝不能算成功，
      否则"少两张卡片"会永远没人发现；
    - ``1``：抛异常（提交失败、epoch 过期等），这才是要报警的。
    """

    from .gold.pipeline import run_gold

    cfg = _cfg(args)
    catalog = build_catalog(cfg)
    themes = [t for t in args.theme.split(",") if t] or None
    epoch_source = None
    if cfg.is_prod:
        if args.epoch is None:
            raise ValueError("生产环境执行 Gold 必须提供 leader epoch（--epoch）")
        control_dsn = os.getenv("LAKEHOUSE_CONTROL_DSN", "").strip()
        if not control_dsn:
            raise ValueError("生产环境执行 Gold 必须配置 LAKEHOUSE_CONTROL_DSN")
        from .gold.epoch import postgres_epoch_source

        epoch_source = postgres_epoch_source(control_dsn, lock_name="metrics-materializer")
    result = run_gold(
        catalog,
        date.fromisoformat(args.date),
        epoch=args.epoch,
        epoch_source=epoch_source,
    )

    payload = result.as_dict()
    if themes:
        # GoldRunResult 是 frozen 的，过滤只发生在输出上——运行结果本身是完整的，
        # 否则 "只跑一个主题" 会让人以为其余主题失败了。
        wanted = set(themes)
        payload["tables"] = {k: v for k, v in payload["tables"].items() if k in wanted}

    text = json.dumps(payload, ensure_ascii=False, indent=2)
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
        print(f"已写入 {args.out}")
    else:
        print(text)

    if result.degraded_tables:
        print(
            "DEGRADED（缺输入，未覆盖旧数据）：" + ", ".join(result.degraded_tables),
            file=sys.stderr,
        )
        return 3
    return 0


def cmd_starrocks(args: argparse.Namespace) -> int:
    """把 Gold 结果推进 StarRocks。

    退出码与 ``gold`` 一致的三档：0 全成功（含幂等重放与空日跳过）、
    3 部分失败、1 全失败或配置错误。**空日不算失败**——那天确实没事件，
    写一个空 batch 反而会掩盖"本该有数"。
    """

    from .gold.starrocks import GoldMaterializer, StarRocksClient, StarRocksConfig

    cfg = _cfg(args)
    catalog = build_catalog(cfg)
    tables = [t for t in args.table.split(",") if t] or None

    sr_cfg = StarRocksConfig.from_env()
    client = StarRocksClient(sr_cfg)
    materializer = GoldMaterializer(catalog, client, state_dir=cfg.state_dir)

    if args.ddl:
        print(materializer.ddl(tables))
        return 0

    if args.since:
        if not args.until:
            print("--since 需要配 --until", file=sys.stderr)
            return 1
        days = _date_range(date.fromisoformat(args.since), date.fromisoformat(args.until))
    elif args.date:
        days = [date.fromisoformat(args.date)]
    else:
        print("需要 --date 或 --since/--until", file=sys.stderr)
        return 1

    reports = [
        materializer.materialize(day, tables, dry_run=args.dry_run, force=args.force)
        for day in days
    ]
    payload = {
        "target": f"{sr_cfg.base_url}/{sr_cfg.database}",
        "dry_run": args.dry_run,
        "days": [r.as_dict() for r in reports],
    }
    text = json.dumps(payload, ensure_ascii=False, indent=2)
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
        print(f"已写入 {args.out}")
    else:
        print(text)

    failed = [r for rep in reports for r in rep.failed]
    if not failed:
        return 0
    print(f"FAILED {len(failed)} 张表：" + ", ".join(r.table for r in failed), file=sys.stderr)
    return 1 if len(failed) == sum(len(r.results) for r in reports) else 3


def _date_range(start: date, end: date) -> list[date]:
    if end < start:
        raise SystemExit(f"--until {end} 早于 --since {start}")
    return [start + timedelta(days=i) for i in range((end - start).days + 1)]


def cmd_dualrun(args: argparse.Namespace) -> int:
    """双跑：从 Silver 重算一遍，与 lh_gold 里已存的数逐格比。

    与 ``reconcile`` 的分工：``reconcile`` 比的是**行数与主键**（有没有丢），
    ``dualrun`` 比的是**数值**（算得对不对）。两者都过才算这一天可信。
    """

    from .gold.dualrun import compare_day, compare_range

    has_date = bool(args.date)
    has_range = bool(args.start or args.end)
    if has_date == has_range:
        print("二选一：用 --date 跑单日，或用 --start/--end 跑区间", file=sys.stderr)
        return 2
    if has_range and not (args.start and args.end):
        print("区间模式必须同时给 --start 和 --end", file=sys.stderr)
        return 2

    cfg = _cfg(args)
    catalog = build_catalog(cfg)
    themes = [t for t in args.theme.split(",") if t] or None

    if has_range:
        report = compare_range(
            catalog,
            date.fromisoformat(args.start),
            date.fromisoformat(args.end),
            themes=themes,
            sample_limit=args.samples,
            on_error=(
                (lambda _d, exc: log.warning("双跑跳过异常日", extra={"error": str(exc)}) or True)
                if args.skip_errors
                else None
            ),
        )
    else:
        report = compare_day(
            catalog,
            date.fromisoformat(args.date),
            themes=themes,
            sample_limit=args.samples,
        )

    text = report.to_markdown()
    if args.out:
        path = Path(args.out)
        if path.suffix == ".json":
            path.write_text(
                json.dumps(report.as_dict(), ensure_ascii=False, indent=2), encoding="utf-8"
            )
        else:
            path.write_text(text, encoding="utf-8")
        print(f"已写入 {path}")
    else:
        print(text)
    return 0 if report.ok else 1


def cmd_sample(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    registry = load_registry(cfg.registry_path or None)
    contracts = Path(cfg.contracts_dir) if cfg.contracts_dir else default_contracts_dir()
    examples = contracts.parent / "examples"
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    lines: list[str] = []
    offsets: dict[tuple[str, int], int] = {}
    produced = 0
    for source in registry:
        example = examples / f"{source.key}.json"
        if not example.exists():
            log.warning("缺少 golden 样本", extra={"source": source.key, "path": str(example)})
            continue
        base = json.loads(example.read_text(encoding="utf-8"))
        base.pop("_note", None)
        for index in range(max(args.per_source, 1)):
            event = json.loads(json.dumps(base))
            # 只唯一化 eventId：主键列可能是时间型（如 GPS 的 reportTime），
            # 加后缀会破坏格式并触发 E006/E005；payload 不变则 payloadHash 也不必重算。
            event["eventId"] = f"{event['eventId']}-{index}"
            topic = source.topic or cfg.kafka.topic
            key = (topic, 0)
            # 改过 payload 必须重算 payloadHash，否则样本会被 DQ-003 拒收（这正是规则该干的事）
            event["payloadHash"] = jcs.payload_hash(
                {
                    "sourceSystem": event["sourceSystem"],
                    "sourceEventType": event["sourceEventType"],
                    "sourceKey": event["sourceKey"],
                    "operation": event["operation"],
                    "payload": event.get("payload") or {},
                }
            )
            for _ in range(max(args.duplicates, 0) + 1):
                offset = offsets.get(key, 0)
                offsets[key] = offset + 1
                lines.append(
                    json.dumps(
                        {"topic": topic, "partition": 0, "offset": offset, "value": event},
                        ensure_ascii=False,
                    )
                )
                produced += 1
    out_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(json.dumps({"ok": True, "path": str(out_path), "events": produced}, ensure_ascii=False))
    return 0


def cmd_doctor(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    checks: list[dict[str, Any]] = []

    def add(name: str, ok: bool, detail: Any = None) -> None:
        checks.append({"check": name, "ok": ok, "detail": detail})

    add("config", True, {"env": cfg.env, "problems": cfg.problems()})
    try:
        registry = load_registry(cfg.registry_path or None)
        add("registry", True, {"version": registry.version, "sources": len(registry)})
    except RegistryError as exc:
        add("registry", False, str(exc))
        registry = None

    try:
        validator = ContractValidator(cfg.contracts_dir or None, registry)
        count = len(list((Path(validator.contracts_dir) / "source").glob("*.json")))
        add("contracts", count > 0, {"dir": str(validator.contracts_dir), "schemas": count})
    except Exception as exc:  # noqa: BLE001
        add("contracts", False, str(exc))

    try:
        catalog = build_catalog(cfg)
        table = open_table(cfg, catalog)
        add("catalog", True, table_summary(table))
    except Exception as exc:  # noqa: BLE001
        add("catalog", False, str(exc))

    try:
        PayloadProtector.from_config(cfg.crypto)
        add("payload-crypto", True, {"mode": cfg.crypto.payload_mode})
    except CryptoError as exc:
        add("payload-crypto", False, str(exc))

    tokenizer = PlateTokenizer.from_config(cfg.crypto)
    add("plate-token", tokenizer.enabled, {"enabled": tokenizer.enabled})
    add("api-token", bool(cfg.api.token), {"configured": bool(cfg.api.token)})

    ok = all(c["ok"] for c in checks if c["check"] in {"config", "registry", "contracts", "catalog", "payload-crypto"})
    print(json.dumps({"ok": ok, "checks": checks}, ensure_ascii=False, indent=2, default=str))
    return 0 if ok else 1


def cmd_config(args: argparse.Namespace) -> int:
    cfg = _cfg(args)
    print(json.dumps(cfg.redacted(), ensure_ascii=False, indent=2))
    return 0


HANDLERS = {
    "bootstrap": cmd_bootstrap,
    "s3-init": cmd_s3_init,
    "ingest": cmd_ingest,
    "silver": cmd_silver,
    "serve": cmd_serve,
    "export": cmd_export,
    "maintain": cmd_maintain,
    "reconcile": cmd_reconcile,
    "gold": cmd_gold,
    "starrocks": cmd_starrocks,
    "dualrun": cmd_dualrun,
    "sample": cmd_sample,
    "doctor": cmd_doctor,
    "config": cmd_config,
}


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        cfg = _cfg(args)
    except ConfigError as exc:
        setup_logging("INFO", "text")
        for problem in exc.problems:
            print(f"配置错误：{problem}", file=sys.stderr)
        return 2
    setup_logging(cfg.log_level, cfg.log_format)
    try:
        return HANDLERS[args.command](args)
    except MaintenanceError as exc:
        print(f"维护作业拒绝执行：{exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
