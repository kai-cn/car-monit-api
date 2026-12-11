# 附录 A：Portal 全量接口迁移矩阵

- 版本：v1.0
- 日期：2026-12-11
- 数据文件：[A-Portal接口迁移矩阵.csv](./A-Portal接口迁移矩阵.csv)（UTF-8 with BOM，452 行 + 表头）
- 来源：`reviews/evidence/portal/endpoints.csv`（基于 `digital-brain-portal/dev` 11364814 的 66 个 Controller 文件静态提取）
- 关联：[03 迁移 Spec](../spec-legacy/03-digital-brain-portal接口迁移Spec.md) §2.3

---

## 1. 结论

| 处置 | 数量 | 占比 | 含义 |
|---|---:|---:|---|
| `MIGRATE` | 66 | 14.6% | 迁到 `/api/v1/portal/metrics/*` 或新 API，旧实现下线 |
| `ADAPT` | 121 | 26.8% | 保留入口，底层改走 API/Gold；响应兼容 |
| `KEEP` | 112 | 24.8% | 保留原实现（配置/认证/视频/对外契约），只补鉴权与审计 |
| `OUT_OF_SCOPE` | 153 | 33.8% | 非车辆事实域（养护/调度/资产/能源/广播/天气/救援），不在本期 |
| **合计** | **452** | **100%** | **100% 有处置码，0 空值** |

> 关键口径：**“100% 处置”不等于“100% 迁移”**。把 153 个非车辆域端点明确标为 `OUT_OF_SCOPE`，是为了让“迁移完成”可被审计，而不是假装全部迁完。
### 1.1 按风险分类

| riskClass | 数量 | 含义 | 测试要求 |
|---|---:|---|---|
| `DATA_DETAIL` | 229 | 明细/列表/导出 | 契约 + 权限 + 分页 + 数据一致性 |
| `DATA_METRIC` | 145 | 指标/统计/排名 | 指标 fixture + 双跑 + 口径签字 |
| `CONFIG` | 61 | 配置/字典/页面/板块 | 回归 + 权限 |
| `AUTH` | 16 | 登录/权限/用户 | 安全测试 |
| `HEALTH` | 1 | 健康检查 | 冒烟 |

> `DATA_*` 共 374 条（82.7%），是迁移与测试的主战场；`CONFIG/AUTH/HEALTH` 可批量回归，但不能“因为不迁就不登记”。


---

## 2. 按业务域统计

| 业务域 | 端点 | MIGRATE | ADAPT | KEEP | OUT_OF_SCOPE |
|---|---:|---:|---:|---:|---:|
| 大屏可视化 | 180 | 32 | 27 | 0 | 121 |
| 路网监测与流量分析 | 91 | 14 | 57 | 8 | 12 |
| 门户配置与权限 | 41 | 0 | 0 | 41 | 0 |
| 收费运营 | 29 | 20 | 0 | 9 | 0 |
| 视频监控 | 29 | 0 | 0 | 29 | 0 |
| 养护与机电 | 25 | 0 | 8 | 0 | 17 |
| 移动端 | 18 | 0 | 15 | 0 | 3 |
| 服务区运营 | 14 | 0 | 14 | 0 | 0 |
| 平台支撑 | 10 | 0 | 0 | 10 | 0 |
| 统一认证 | 9 | 0 | 0 | 9 | 0 |
| 对外接口 | 6 | 0 | 0 | 6 | 0 |
| **合计** | **452** | **66** | **121** | **112** | **153** |

---

## 3. 逐 Controller 明细

| 业务域 | Controller | 端点 | MIGRATE | ADAPT | KEEP | OUT_OF_SCOPE |
|---|---|---:|---:|---:|---:|---:|
| 养护与机电 | `MaintainController` | 3 | 0 | 0 | 0 | 3 |
| 养护与机电 | `SafetySupervisionController` | 2 | 0 | 0 | 0 | 2 |
| 养护与机电 | `TunnelController` | 12 | 0 | 0 | 0 | 12 |
| 养护与机电 | `WeighController` | 8 | 0 | 8 | 0 | 0 |
| 大屏可视化 | `AssetCloudController` | 7 | 0 | 0 | 0 | 7 |
| 大屏可视化 | `BigScreenController` | 35 | 15 | 6 | 0 | 14 |
| 大屏可视化 | `DailyController` | 2 | 0 | 2 | 0 | 0 |
| 大屏可视化 | `DispatchController` | 23 | 0 | 0 | 0 | 23 |
| 大屏可视化 | `DispatchNewController` | 24 | 0 | 0 | 0 | 24 |
| 大屏可视化 | `InControlController` | 7 | 0 | 0 | 0 | 7 |
| 大屏可视化 | `MaintainCloudController` | 39 | 0 | 0 | 0 | 39 |
| 大屏可视化 | `NewBigScreenController` | 32 | 12 | 14 | 0 | 6 |
| 大屏可视化 | `RescueStaticsController` | 1 | 0 | 0 | 0 | 1 |
| 大屏可视化 | `ServiceCloudController` | 5 | 0 | 5 | 0 | 0 |
| 大屏可视化 | `TollCloudController` | 5 | 5 | 0 | 0 | 0 |
| 对外接口 | `TollMonitorController` | 6 | 0 | 0 | 6 | 0 |
| 平台支撑 | `GeneratorController` | 9 | 0 | 0 | 9 | 0 |
| 平台支撑 | `MonitorController` | 1 | 0 | 0 | 1 | 0 |
| 收费运营 | `ScreenTollController` | 6 | 6 | 0 | 0 | 0 |
| 收费运营 | `TollCacheController` | 5 | 0 | 0 | 5 | 0 |
| 收费运营 | `TollDynamicController` | 1 | 0 | 0 | 1 | 0 |
| 收费运营 | `TollLineNumberController` | 1 | 0 | 0 | 1 | 0 |
| 收费运营 | `TollageController` | 14 | 14 | 0 | 0 | 0 |
| 收费运营 | `WindowTollController` | 2 | 0 | 0 | 2 | 0 |
| 服务区运营 | `ServiceAreaController` | 2 | 0 | 2 | 0 | 0 |
| 服务区运营 | `ServiceAreaPcBigScreenController` | 1 | 0 | 1 | 0 | 0 |
| 服务区运营 | `ServiceAreaPcController` | 8 | 0 | 8 | 0 | 0 |
| 服务区运营 | `ServiceAreaPcPopupController` | 3 | 0 | 3 | 0 | 0 |
| 移动端 | `GantryPhoneController` | 8 | 0 | 8 | 0 | 0 |
| 移动端 | `HitchController` | 3 | 0 | 0 | 0 | 3 |
| 移动端 | `NearbyController` | 2 | 0 | 2 | 0 | 0 |
| 移动端 | `PhoneCarFlowController` | 5 | 0 | 5 | 0 | 0 |
| 统一认证 | `SsoController` | 9 | 0 | 0 | 9 | 0 |
| 视频监控 | `MonitorController` | 7 | 0 | 0 | 7 | 0 |
| 视频监控 | `PcVideoCloudController` | 3 | 0 | 0 | 3 | 0 |
| 视频监控 | `PcVideoController` | 8 | 0 | 0 | 8 | 0 |
| 视频监控 | `VideoCloudController` | 2 | 0 | 0 | 2 | 0 |
| 视频监控 | `VideoController` | 9 | 0 | 0 | 9 | 0 |
| 路网监测与流量分析 | `AlarmController` | 9 | 0 | 9 | 0 | 0 |
| 路网监测与流量分析 | `BrainFlowRankController` | 15 | 12 | 3 | 0 | 0 |
| 路网监测与流量分析 | `BriefController` | 3 | 0 | 3 | 0 | 0 |
| 路网监测与流量分析 | `CarFlowCacheController` | 3 | 0 | 3 | 0 | 0 |
| 路网监测与流量分析 | `CarFlowController` | 2 | 2 | 0 | 0 | 0 |
| 路网监测与流量分析 | `CrossCacheController` | 7 | 0 | 7 | 0 | 0 |
| 路网监测与流量分析 | `HandleAreaResourceController` | 1 | 0 | 0 | 1 | 0 |
| 路网监测与流量分析 | `LaneCacheController` | 1 | 0 | 0 | 1 | 0 |
| 路网监测与流量分析 | `LocationPlatformController` | 2 | 0 | 2 | 0 | 0 |
| 路网监测与流量分析 | `NewEnergyController` | 4 | 0 | 0 | 0 | 4 |
| 路网监测与流量分析 | `OptionController` | 6 | 0 | 0 | 6 | 0 |
| 路网监测与流量分析 | `PcRealTimeTrafficController` | 2 | 0 | 2 | 0 | 0 |
| 路网监测与流量分析 | `RealTimeEventController` | 8 | 0 | 8 | 0 | 0 |
| 路网监测与流量分析 | `RealTimeTrafficController` | 1 | 0 | 1 | 0 | 0 |
| 路网监测与流量分析 | `RoadBroadcastController` | 8 | 0 | 0 | 0 | 8 |
| 路网监测与流量分析 | `SectionController` | 2 | 0 | 2 | 0 | 0 |
| 路网监测与流量分析 | `TrafficIncidentController` | 3 | 0 | 3 | 0 | 0 |
| 路网监测与流量分析 | `TrafficPoliceController` | 14 | 0 | 14 | 0 | 0 |
| 门户配置与权限 | `BrainUIController` | 1 | 0 | 0 | 1 | 0 |
| 门户配置与权限 | `PermissionController` | 4 | 0 | 0 | 4 | 0 |
| 门户配置与权限 | `SyncController` | 4 | 0 | 0 | 4 | 0 |
| 门户配置与权限 | `TBrainBoardController` | 9 | 0 | 0 | 9 | 0 |
| 门户配置与权限 | `TBrainGroupController` | 9 | 0 | 0 | 9 | 0 |
| 门户配置与权限 | `TBrainGroupTypeController` | 4 | 0 | 0 | 4 | 0 |
| 门户配置与权限 | `TBrainPageController` | 6 | 0 | 0 | 6 | 0 |
| 门户配置与权限 | `UserBoardPageController` | 1 | 0 | 0 | 1 | 0 |
| 门户配置与权限 | `XtUserController` | 3 | 0 | 0 | 3 | 0 |
| **合计** | **66 文件 / 64 类名** | **452** | **66** | **121** | **112** | **153** |

> `MonitorController` 在两个域各有一个同名类（平台支撑 1 个健康检查、视频监控 7 个），按 `category+controller` 分开统计，避免重名合并。

---

## 4. 字段定义

| 字段 | 取值 | 说明 |
|---|---|---|
| `endpointId` | `EP-0001`… | 稳定 ID，用于排期/测试/审计 |
| `category` | 11 个业务域 | 与 Portal 代码目录一致 |
| `controller` / `method` / `path` | 原样 | 来自静态提取 |
| `riskClass` | `DATA_METRIC/DATA_DETAIL/CONFIG/AUTH/HEALTH` | 决定测试深度 |
| `currentSource` | Redis/外部 API/本地服务/视频平台 | 现状数据来源（推断） |
| `disposition` | `MIGRATE/ADAPT/KEEP/OUT_OF_SCOPE` | 处置码 |
| `targetApiOrGold` | 新端点或 `-` | `MIGRATE/ADAPT` 必填 |
| `phase` | `M0/M2/M3/M5` | 迁移阶段 |
| `owner` | Portal 子团队 | 责任 |
| `switch` | `portal.metrics.<domain>.mode` / `portal.adapter.<domain>.mode` / `-` | 灰度/回滚开关 |
| `contractTest` | `CT-…` / `-` | 契约测试编号 |
| `rollback` | `switch=off` / `n/a` | 回滚动作 |
| `reason` | 文本 | 处置理由（尤其 `KEEP/OUT_OF_SCOPE`） |

---

## 5. 门禁（CI 可执行）

```bash
# 1) 行数与空值（16 列全量非空校验）
python3 - <<'EOF'
import csv
rows=list(csv.DictReader(open('appendix/A-Portal接口迁移矩阵.csv',encoding='utf-8-sig')))
assert len(rows)==452, len(rows)
for r in rows:
    for k,v in r.items():
        assert (v or '').strip(), (r['endpointId'], k)
    assert r['disposition'] in ('MIGRATE', 'ADAPT', 'KEEP', 'OUT_OF_SCOPE'), r
    assert r['riskClass'] in ('DATA_METRIC', 'DATA_DETAIL', 'CONFIG', 'AUTH', 'HEALTH'), r
    if r['disposition'] in ('MIGRATE', 'ADAPT'):
        assert r['targetApiOrGold'].startswith('/api/'), r
        assert r['contractTest'].startswith('CT-'), r
print('OK', len(rows))
EOF

# 2) 统计
python3 -c "
import csv,collections
rows=list(csv.DictReader(open('appendix/A-Portal接口迁移矩阵.csv',encoding='utf-8-sig')))
print(collections.Counter(r['disposition'] for r in rows))
"
```

**门禁规则**：

1. 452 行、`disposition` 无空值；否则阻断 M1。
2. `MIGRATE/ADAPT` 必须有 `targetApiOrGold` + `contractTest`；否则阻断对应域灰度。
3. `KEEP/OUT_OF_SCOPE` 必须有 `reason` 与 `owner`；否则阻断评审。
4. 新增 Portal 端点必须先在本矩阵登记，再写代码。

---

## 6. 已知限制

1. 静态提取只能识别注解/映射，**不能证明该端点在生产被调用**；`KEEP` 的端点仍需按网关日志盘点真实调用方。
2. `currentSource` 为代码推断，未逐条运行验证；`MIGRATE/ADAPT` 前需补数据血缘。
3. 同名 Controller 在不同模块可能重名；本表按 `category+controller` 区分。
4. 矩阵不包含 Portal 的定时任务、MQ 消费者、内部 Service 调用；这些在 [01 §12](../spec-legacy/01-总体架构设计.md) 与 [10 §4](../spec-legacy/10-实施路线与迁移Runbook.md) 单独治理。
