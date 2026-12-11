# EV-07 时序物理可达性验证（推进仍未解决项，如实登记）

22 号文档 §7.2 登记 EV-07 有两个独立缺陷：**坐标缺失**（上一轮已修，见 `../ev07-coord/`）
与**时序物理不可达**（e2e-real 实测 1744 条超速）。本轮对后者做了确定性验证，结论如下。

## 结论先行

> **当前造数器代码已物理可达，超速根因是 2026-12-06 旧数据，不是当前代码的活跃缺陷。**
> 但**全链路 e2e-real 未用新造数器重跑**，因此不宣称「e2e-real 已转绿」——只宣称
> 「造数器代码在等价校验算法下、对齐 real 规模时零超速」。

## 根因时间线（git 可追溯）

| 时间 | 事件 | 证据 |
|---|---|---|
| 2026-12-06 | e2e-real 造数并校验，得 1744 条 IMPLAUSIBLE_SPEED、最高 967 km/h | `evidence/20261209-upgrade/ev10-e2e/real/verify-report.txt` |
| 2026-12-07 17:53 | 造数器 `TripPlanner` 重写：由「随机撒点」改为「按里程/速度推进时间」 | commit `03873b6`，源码注释原文「本类按上述约束生成时间轴，而不是随机撒点——随机撒点无法通过任何合理性校验」 |

超速点对（`FEE_RECORD→FEE_STATION_EXIT`、`STATION_CAPTURE→GANTRY_CAPTURE` 等）的根因是：
校验器 `TrailVerifier` 用**经纬度直线距离 / 时间差**算速度，`GeoUtils.distanceMeters(...)/seconds*3.6`；
旧造数器用随机时间，收费站/服务区经纬度偏离主线时直线跨度大而时间差小 → 折算速度超标。
新造数器用 `segmentKm/speed` 推进时间（`TripPlanner.plan` 第 175-178、214-216 行），
时间与沿路里程自洽，直线距离/时间差自然落在阈值内。

## 验证方法（两级确定性单测，算法与 TrailVerifier 逐行一致）

两级测试都用 `GeoUtils.distanceMeters(prev,curr)/seconds*3.6` 且阈值 200 km/h，
与 `TrailVerifier` 第 178-184 行完全相同。

1. **点层** `TripPlannerPhysicalTimingTest`：直接校验 `plan.getPoints()` 序列，
   600 趟行程，覆盖 gantry/toll/service 三类设施间跳变。结果：0 违规。
2. **事件层** `EventLayerPhysicalTimingTest`（更贴近 e2e-real）：
   - 用当前 `EventFactory` 生成全部 8 类事件；
   - 按 `EnvelopeParser.resolveTime` 的字段映射提取各类 captureTime
     （FEE_RECORD→transtime / FEE_STATION_EXIT→extime / GANTRY·STATION→snapshottime / SERVICE→crosstime …）；
   - 用设备 payload 的 lon/lat（本轮坐标兜底后 8 类均携带）；
   - 6 个 seed × 1000 次规划 = **4971 趟有效行程**（对齐 real 的 5628 车），按 captureTime 排序逐对校验。
   - 结果：**0 违规**，5 万余相邻点对全部 ≤ 200 km/h。

单测结果见 `point-layer-test.txt`、`event-layer-test.txt`。flink 全模块 179 用例全绿（原 177 + 新增 2）。

## 仍未闭环（如实登记）

- **全链路 e2e-real 未重跑**：需 `docker compose down -v` 清卷重建 PG/Kafka/Flink/Redis/ES/CDC
  等 13 服务 + 全量重造 5628 车数据 + 重新提交作业 + 跑 TrailVerifier。本轮环境容器重启后
  Kafka 出现 `DUPLICATE_BROKER_REGISTRATION`（有状态元数据冲突），需清卷才能恢复，
  成本与风险较高，未执行。因此报告中的 1744 条仍是旧快照数字。
- 若要最终关闭 EV-07：用当前代码跑一次完整 e2e-real，确认 `IMPLAUSIBLE_SPEED` 归零、
  `MISSING_COORDINATE` 归零（后者已由 `../ev07-coord/` 的坐标兜底修复覆盖）。

## 复现

```bash
cd car-monit-flink
mvn -q -pl flink-trail-simulator -am \
  -Dtest=TripPlannerPhysicalTimingTest,EventLayerPhysicalTimingTest \
  -Dsurefire.failIfNoSpecifiedTests=false test
```
