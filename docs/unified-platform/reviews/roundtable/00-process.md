# 统一架构与接口迁移 Spec · 对抗性圆桌审核流程

- 日期：2026-12-10
- 目标：在独立审核报告基础上，启动多个独立会话进行对抗性审核、讨论、修订与互相审核，最终形成一套更好的生产级架构与接口迁移 Spec，并尽量达成多数一致。
- 角色边界：
  - `digital-brain-portal`：数字大脑门户、大屏、展示、视频和业务管理。
  - `car-monit-backend`：管理端、权限、业务编排和 API 消费；不直接查询底层事实库。
  - `car-monit-api`：在线流水、车辆轨迹、GaussDB、ES、Redis、查询及导出。
  - 独立湖仓平台：Kafka 原始归档、Iceberg Bronze/Silver/Gold、历史重算、跨主题分析。

## 1. 工作区（持久化）

| 路径 | 内容 |
|---|---|
| `/workspace` | digital-brain-portal `dev` 基线 |
| `/workspace/audit/repos/car-monit-backend` | Backend `master` 基线 |
| `/workspace/audit/repos/car-monit-api` | API `docs/unified-digital-brain-lakehouse-spec`（含基线 `iot-flink-deepseek`） |
| `/workspace/audit/repos/car-monit-api/docs/unified-platform` | 被审 Spec 01–05 |
| `/workspace/doc/接口分析/统一架构与接口迁移Spec-独立审核报告.md` | 独立审核报告 |
| `/workspace/audit/evidence/EVIDENCE-INDEX.md` | 证据索引（E00–E40） |
| `/workspace/audit/FINDINGS.json` | 机器可读发现（6 P0 + 11 P1 + 13 P2） |
| `/workspace/audit/roundtable/` | 圆桌产物 |

## 2. 角色与会话

采用 **3 个独立会话（奇数，避免平票）**：

| 会话 | 角色 | 关注点 | Round 1 产物 |
|---|---|---|---|
| A | 架构对抗审核员 | 系统边界、SoR、在线/湖仓解耦、数据流、部署/容量/安全、可生产落地 | `round1/A-architecture-review.md` |
| B | Spec/接口迁移对抗审核员 | 452 端点覆盖、字段/契约、权限、指标字典、双轨/灰度/回滚、验收 | `round1/B-spec-review.md` |
| C | 红队/一致性审核员 | 代码与 Spec 矛盾、证据有效性、遗漏场景、失败模式、反例 | `round1/C-redteam-review.md` |

## 3. 轮次

### Round 1：独立对抗审核
每个会话独立阅读 Spec、三仓代码、已有审核报告与证据索引，输出自己的审核报告。不得修改仓库代码；只写自己的报告文件。

### Round 2：互相审核
每个会话阅读另外两份 Round 1 报告，输出：同意/不同意及证据、遗漏问题、修订建议、对另外两份报告的证据核验。产物：`round2/A-cross-review.md`、`round2/B-cross-review.md`、`round2/C-cross-review.md`、`round2/consensus-map.md`。

### Round 3：共同产出 v0.2
- A 起草 `round3/architecture-v0.2.md`；
- B 起草 `round3/spec-v0.2.md`；
- C 红队审核 `round3/redteam-review-v0.2.md`；
- A/B 修订 v0.2.1，C 复核；再修订 v0.2.2，C 复核。

### Round 4：投票与共识
每个会话对 v0.2.2 架构与 Spec 分别投票：APPROVE / CONDITIONAL / REJECT。至少 2/3 同意即为多数共识。产物：`round4/A-vote.md`、`round4/B-vote.md`、`round4/C-vote.md`、`round4/votes.md`、`final/consensus.md`。

## 4. 规则

1. **证据优先**：每个事实性结论必须引用具体文件:行、代码、表结构、官方文档或可复现命令；禁止臆测。
2. **区分事实与建议**：建议可以前瞻，但必须说明依据；不得把规划数写成实测。
3. **不修改源码**：只写 `/workspace/audit/roundtable/`；不得修改三个仓库的源码/配置/DDL。
4. **不复述凭据**：引用 `application-dev.yml` 只写字段/行号，不写值。
5. **保留过程**：讨论、分歧、修订理由、投票都要落盘。
6. **生产视角**：任何“可生产落地”结论必须回答：谁部署、谁运维、失败怎么办、如何回滚、如何验收。

## 5. 最终结果

- 3/3 CONDITIONAL：设计基线有条件通过；生产实施不通过；不批准 M1 开发冻结。
- 详见 `final/consensus.md`、`final/roundtable-summary.md`。
