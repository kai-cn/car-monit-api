# 证据包：造数质量修复 + 轨迹标识设计评估（2026-12-28）

对应报告：`docs/flink/61-造数质量与轨迹标识设计评估-20261228.md`

## 目录

```
scripts/   可复现脚本（SQL / Python / Java / bash）
logs/      各脚本原始输出
results/   结构化结果（JSON/Markdown）与修复补丁
```

## 一键复现

```bash
bash scripts/run_all.sh
```

前置条件：
1. PostgreSQL 5433 可用，库 `traffic` 内 `jl_data01` 有 legacy 原表与 dim_* 字典（本次验证用 `cmt-pg18` 容器，密码 `pg-test-2026`）；
2. 工作区干净（`run_all.sh` 会用 `git checkout` 回到 HEAD 生成「修复前」基线，再 `git apply results/seed-quality-fix.patch` 恢复修复）；
3. `/opt/jdks/jdk21` 与离线 Maven 仓库可用（脚本内 `mvn -o`）。

## 结果文件

| 文件 | 说明 |
|---|---|
| `results/quality_compare_before.{json,md}` | 修复前 seed vs legacy 逐列非空率（60 个缺陷列） |
| `results/quality_compare.{json,md}` | 修复后逐列非空率（0 缺陷） |
| `results/defect_summary.{json,md}` | 缺陷列清单 + legacy 非空率 + 修复前后 + 根因 |
| `results/identifier_analysis.json` | 轨迹点解码统计、pointUuid 唯一性与匹配率、cid 交集 |
| `results/seed-quality-fix.patch` | 本次造数修复补丁（4 个文件） |

## 说明

- 所有验证都在 `jl_seedcheck` schema 内进行，未改动 `jl_data01` 的正式数据；`jl_data01` 仅做只读查询。
- `logs/02_generate_all_before.log` 为「修复前」基线造数日志，`logs/02_generate_all.log` 为「修复后」日志。
- 批量造数的轨迹点来自 `TripPlan` 而非事件流（state 分布与 legacy 不一致），报告 §2.5 有实测与取舍说明。
