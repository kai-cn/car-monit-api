# 17. Go-Live 清单与变更单（T-24）

- 版本：v1.5（2026-12-12）
- 状态：**上线前唯一放行清单**。11 项与 `README.md` §6 逐条对应，由
  `tools/unified-platform/golive_check.py` 校验"证据文件真实存在、责任人已填、三方签字位齐全"。
- 规则：**任一项没有证据 = 不放行**；"我们确认过了"不是证据。

---

## 1. 放行清单（11 项）

| # | 验收项（与 README §6 一致） | 证据（文件 / 命令） | 责任人 | 状态 |
|---|---|---|---|---|
| 1 | 三仓生产版本/配置/数据源重新核验 | `docs/unified-platform/v1.0/14-版本基线与镜像清单.md` | 架构组 | 待签字 |
| 2 | 452 端点矩阵 100% 处置码，CI 空值 0 | `tools/unified-platform/matrix_review.py` | 架构组 | 门禁通过 |
| 3 | 事件契约、双键、修订流、字段映射通过 golden | `tools/unified-platform/validate_events.py` | 契约组 | 门禁通过 |
| 4 | 身份桥与 8 类越权测试通过 | `pro-business-api/src/test/java/com/ruoyi/base/auth/PortalAuthzTest.java` | 安全组 | 门禁通过 |
| 5 | 导出审批与 introspection 通过 | `pro-business-api/src/test/java/com/ruoyi/base/v3/export/approval/ExportApprovalTest.java` | 安全组 | 门禁通过 |
| 6 | ES 五步门禁 + `REBUILD` + `payloadHash` 通过 | `tools/unified-platform/es_cutover.py` | 搜索组 | 门禁通过 |
| 7 | Bronze offset 全覆盖对账 + `pre_bronze_gap` 签字 | `car-monit-lakehouse/scripts/check_layer_contract.py` | 湖仓组 | 门禁通过 |
| 8 | 图片生命周期/对账/删除审计通过 | `tests/lifecycle/lifecycle_sim.py` | 湖仓组 | 门禁通过 |
| 9 | 容量压测 T1–T12 达标（含 5,000/s 突发、1 亿/日连续 30 天） | `tests/perf/scenarios.py` | 性能组 | 待现网 |
| 10 | 业务指标、PII/保留、RTO/RPO、成本签字 | `docs/unified-platform/reviews/v1.6-dr/01-灾备演练方案.md` | 业务/运维 | 待签字 |
| 11 | 公开仓库凭据轮换 + Secret Scan 门禁 | `docs/security/secret_scan.py` | 安全组 | 门禁通过 |

> 第 9 项状态"待现网"是**如实**：`tests/perf/` 只提供场景定义与本地微基准，
> T1–T3/T6/T8–T12 必须在压测环境出数（见 `reviews/v1.6-perf/01-本地微基准.md`）。

## 2. 三方签字

上线必须三方同时签字；缺一方即视为未放行。

| 角色 | 签字人 | 日期 | 结论 |
|---|---|---|---|
| 业务负责人 | ____________ | ____-__-__ | 同意 / 不同意 |
| 运维负责人 | ____________ | ____-__-__ | 同意 / 不同意 |
| 安全负责人 | ____________ | ____-__-__ | 同意 / 不同意 |

## 3. 变更单模板

```
变更单号：CHG-YYYYMMDD-NN
变更类型：上线 / 灰度 / 回滚 / 配置
影响范围：域（gantry|toll|boundary|service_area|incident|equipment）+ 机构范围
变更前状态：____________
变更后状态：____________
回滚方案：开关置 off / 网关切回旧 API（择一，必须写明时限）
回滚演练：是 / 否（否 → 不允许上线）
观察窗口：30 min / 24 h / 7 d
值班安排：主班 ____ 备班 ____
三方签字：业务 ____ 运维 ____ 安全 ____
```

## 4. 放行门禁

```bash
python3 tools/unified-platform/golive_check.py
# 11 项齐全、证据存在、责任人已填、三方签字位存在、无"已通过"无日期
```

门禁不通过时的处置：**不允许用"先上线后补证据"**。补证据的成本远低于回滚。

## 5. 与灰度 Runbook 的关系

- 本文件回答"**能不能上线**"；
- `16-灰度Runbook与六域开关.md` 回答"**上线后怎么一点点放量、出事怎么退**"。

两者缺一不可：只有清单没有 Runbook，上线当天没人知道先开哪个域；
只有 Runbook 没有清单，等于没有准入门槛。
