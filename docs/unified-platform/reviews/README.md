# 统一架构与接口迁移 Spec · 审核产物

本目录保存 2026-12-10 对 `docs/unified-platform` 的独立审核与对抗性圆桌审核产物。

> **路径说明（2026-12-11）**：本目录内的 `docs/unified-platform/0X-*.md` 路径引用是**审查时点**的文件位置，属于证据快照，刻意不改写。这些文件已于 2026-12-11 整体迁入 [`../spec-legacy/`](../spec-legacy/README.md)，**内容未改动**；按同名到 `spec-legacy/` 下查找即可，行号仍然有效。

## 最终结论

**3/3 CONDITIONAL：设计基线有条件通过，生产实施不通过；不批准 M1 开发冻结。**

- 最终共识：`roundtable/final/consensus.md`
- 过程总结：`roundtable/final/roundtable-summary.md`
- 共识架构：`roundtable/final/architecture-v0.2.md`
- 共识 Spec：`roundtable/final/spec-v0.2.md`

## 主要产物

| 文件 | 内容 |
|---|---|
| `2026-12-10-independent-review.md` | 独立审核报告（6 P0 + 11 P1 + 13 P2） |
| `2026-12-10-evidence-index.md` | 审核结论 → 代码/Spec 文件:行 证据索引（E00–E40） |
| `2026-12-10-findings.json` | 机器可读审核发现 |
| `evidence/` | 基线、Portal 452 端点、代码行号、Spec 行号等证据副本 |
| `roundtable/README.md` | 圆桌流程与全部轮次索引 |
| `roundtable/round1/` | A 架构 / B Spec / C 红队独立审核 |
| `roundtable/round2/` | 交叉审核与共识地图 |
| `roundtable/round3/` | v0.2 / v0.2.1 / v0.2.2 架构、Spec、红队复核 |
| `roundtable/round4/` | 三方正式投票（均 CONDITIONAL） |
| `roundtable/final/` | 最终共识、架构、Spec、过程总结 |
| `audit-workspace-README.md` | 审核工作区目录与基线说明 |

## 关键关闭条件（R4-1～R4-5）

1. B4 `approvalToken` claims/exp/introspection 统一；
2. B6+B3 `leader_epoch` DDL/锁 key/租约 + 缓存键统一；
3. B1+B2 `pre_bronze_gap` offset 粒度 + `plateToken` 仅湖仓输出 + DELETE 审计行；
4. D-01～D-06 落盘：452 行矩阵、10 端点 OpenAPI、metric inventory/fixtures、5 个 DDL、REBUILD/payloadHash、UUM/审批/JWKS 签字；
5. 业务/安全签字：`pre_bronze_gap`、`M5-B`/`dws_*`、PII/保留期、RTO/RPO/成本。

## 下一步

1. v0.2.3 文本同步（R4-1～R4-3），目标 diff=0；
2. M0 基线（Portal 生产版本、Backend Kafka consumer 是否启用、Redis 生产者、452 矩阵）；
3. MVE-1/2/3/5/6/7/11；
4. D-01～D-06 落盘；
5. 业务/安全签字。

在上述完成前，不批准 M1 开发冻结、不批准生产变更。
