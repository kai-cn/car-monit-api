# 统一架构与接口迁移 Spec 独立审核工作区

本目录是三仓代码、Spec 文档、证据文件与圆桌审核产物的持久化工作区。

## 目录

| 路径 | 内容 |
|---|---|
| `repos/car-monit-api/` | `kai-cn/car-monit-api`，检出 `docs/unified-digital-brain-lakehouse-spec`；保留 `origin/iot-flink-deepseek` 基线 |
| `repos/car-monit-backend/` | `kai-cn/car-monit-backend`，`master` 基线 |
| `/workspace/` | `kai-cn/digital-brain-portal`，`dev` 基线 `11364814...` |
| `evidence/` | 基线、Portal 452 端点、代码行号、Spec 行号等证据 |
| `evidence/EVIDENCE-INDEX.md` | 审核结论 → 文件:行 的完整映射（E00–E40） |
| `evidence/portal/endpoints.csv` | Portal 452 个有效端点全量清单 |
| `evidence/portal/counts.txt` | Portal 端点/业务域计数 |
| `FINDINGS.json` | 机器可读发现（6 P0 + 11 P1 + 13 P2） |
| `roundtable/` | 3 个独立会话的对抗审核、v0.2/v0.2.1/v0.2.2、红队复核、投票与最终共识 |

## 报告

- 独立审核报告：`/workspace/doc/接口分析/统一架构与接口迁移Spec-独立审核报告.md`
- 最终共识：`/workspace/audit/roundtable/final/consensus.md`
- 过程总结：`/workspace/audit/roundtable/final/roundtable-summary.md`

## 基线

- Portal：`11364814b794dd32cc0c52cf96cd7726ef2ceadc`（2026-02-06）
- Backend：`c78d3dd30b3b9f7cebe048d50ddf595916867a64`（2026-12-04）
- API：`7abd157ac986c57bb3706856341e5648993d9a97`（2026-12-09，`iot-flink-deepseek`）
- Spec 分支：`a7b6e00d5216f4043b701a8ee96b96a43254a352`（2026-12-10）；相对基线仅新增 6 个 `docs/unified-platform/*` 文档，无代码/DDL/路由变更

## 说明

- `repos/*` 为浅克隆；`car-monit-api` 已 fetch `iot-flink-deepseek` 用于对比。
- 所有证据行号以当前基线 commit 为准；若上游分支更新，需要重新执行 `git log -1` 与 `grep -n` 更新。
- 本目录不包含任何生产凭据；`application-dev.yml` 仅记录字段行号，不复制值。
