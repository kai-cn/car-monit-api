# opt2 25M 优化前后 / 50M 优化后 性能实测证据（2026-12-27）

本目录保存「25M 基线 → 25M 优化 → 50M 三表（+fee_ext）优化后」的原始实测结果、
运行日志、导出样例、前端截图与复现脚本。汇总对比表见 [`COMPARISON.md`](COMPARISON.md)
（由 `scripts/82_compare_25m50m.py` 生成）。

## 1. 目录结构

| 目录 | 内容 |
|---|---|
| `baseline-25m/` | 25M 四表（snapshot / fee / fee_ext / trail 各 2500 万）优化前基线：`perf-results.json`（66 全量）、`opt-focus-pre25.json`（81 聚焦）、`perf-trail-fix.json`（69 轨迹）、`frontend-perf.json`（67 前端）、`logs/`、`exports/`、`screenshots/` |
| `optimized-25m/` | 同一份 25M 数据在建立覆盖索引 + trgm 索引后的复测：`perf-results.json`、`opt-focus-post25.json`、`logs/` |
| `optimized-50m/` | 50M 四表（各 5000 万，总计 2 亿行）在覆盖索引 + trgm + 路段条件下推修复后的全量复测：`perf-results.json`、`opt-focus-post50.json`、`perf-trail-fix.json`、`frontend-perf.json`、`logs/`、`exports/`、`screenshots/` |
| `scripts/` | 本轮使用的容器启动、索引重建、50M 造数、聚焦基准与对比汇总脚本快照 |

## 2. 关键实测结论

| 项目 | 25M 优化前 | 25M 优化后 | 50M 优化后 |
|---|---:|---:|---:|
| `snapshot_typ_gantry_section_90d` 冷 | 25.844s | 0.107s | 0.166s |
| `fee_gantry_platecolor_tradetype_90d` 热 | 12.768s | 0.139s | 0.249s |
| `fee_export_typ_gantry_90d`（API 1 万行） | HTTP 500 30s 超时 | HTTP 500 30s 超时 | HTTP 200 12.194s（热态 0.44s） |
| 前端 `fee_export_ui_gantry_90d` | HTTP 504 失败 | — | 成功下载 10000 行 15.032s |
| 前端 `snapshot_gantry_section_90d` | 3.186s | — | 0.141s |
| 轨迹短片段 7d（`LIKE '%xxx%'`） | HTTP 500 38.987s 超时 | 0.057s | 1.525s |
| 轨迹短片段 90d | 29.713s | 2.009s | 3.182s |
| 前端网络 4xx/5xx / 控制台错误 | 1 / 1 | — | 0 / 0 |

## 3. 数据规模与环境

- 容器 `cmt-pg18`（PostgreSQL 18.7，端口 5433）：`shared_buffers=3GB`、`work_mem=128MB`、
  `effective_cache_size=6GB`、`maintenance_work_mem=1GB`（索引重建）、`synchronous_commit=off`、
  `max_parallel_workers_per_gather=0`；造数期间 `autovacuum=off`，完成后恢复并全量 `VACUUM (ANALYZE)`。
- Redis 7 三主集群（7000/7001/7002）。
- 50M 档实测规模：`snapshot=50,000,000`、`fee=50,000,000`、`fee_ext=50,000,000`、`trail=50,000,000`，
  库大小约 93 GB，数据时间范围 `2025-09-02 ~ 2025-12-01`。
- 50M 造数：`总行数=200,000,000`，耗时 **1861.0s**，吞吐 **107,467 行/s**；随后索引重建 + ANALYZE +
  四表全量 VACUUM，整脚本（`80_rebuild_optimized_50m.sh`）总耗时约 2 小时。

## 4. 复现步骤

```bash
cd car-monit-api

# 1) 启动 PG18（3GB buffer）+ Redis
bash deploy/repro/00_start_containers.sh
docker exec redis-cluster-7000 redis-cli -p 7000 --cluster create \
  127.0.0.1:7000 127.0.0.1:7001 127.0.0.1:7002 --cluster-replicas 0 --cluster-yes

# 2) 50M 四表造数 + 索引 + ANALYZE + 全量 VACUUM（会清空四表，约 2 小时）
OUT_DIR=$PWD/docs/flink/evidence/20261227-opt2-25m50m-perf/optimized-50m \
  bash deploy/repro/80_rebuild_optimized_50m.sh

# 3) 启动三服务（API 9902 / Backend 9989 / 前端 8080）
LOG_DIR=/tmp/opt2-logs bash deploy/repro/10_start_services.sh

# 4) 性能实测（66 全量 / 81 聚焦 / 70 列表 / 69 轨迹 / 67 前端）
OUT_DIR=$PWD/docs/flink/evidence/20261227-opt2-25m50m-perf/optimized-50m \
  python3 deploy/repro/66_perf_25m_bench.py
OUT_DIR=$PWD/docs/flink/evidence/20261227-opt2-25m50m-perf/optimized-50m TAG=post50 \
  python3 deploy/repro/81_opt_focus_bench.py
export OUT_DIR=$PWD/docs/flink/evidence/20261227-opt2-25m50m-perf/optimized-50m
python3 deploy/repro/70_backend_lists_10.py
python3 deploy/repro/69_trail_fix_rebench.py
python3 deploy/repro/67_frontend_25m.py

# 5) 生成对比表
python3 deploy/repro/82_compare_25m50m.py
```

> 注意：`66_perf_25m_bench.py` 的冷态用例通过 `docker restart cmt-pg18` 清空 shared_buffers，
> 但 OS page cache 仍保留部分热页；50M 档在 8.2GB 内存 / 5 核沙箱中运行，导出类用例的冷态主要受
> 1 万行随机回表 I/O 支配。

## 5. 说明与限制

- 25M 档基线使用典型门架 `G006036032000520010`（90d 47,042 行）；50M 档由脚本重新发现为
  `G006036032003210010`（90d 82,611 行），对比时需注意行数差异。
- `66` 的 API 导出用例不在每次冷启动后执行，属于「部分热态」，因此 25M/50M 之间 1 万行导出的
  秒级差异主要来自数据量翻倍与回表页冷热，而非 SQL 退化。
- 轨迹短片段 7d 在 50M 下为 1.5s（DB 层 `count` 仅 5.7ms，GIN trgm 命中），其余耗时在 API 组装/装饰；
  25M 优化后 0.057s 属缓存热态特例。
