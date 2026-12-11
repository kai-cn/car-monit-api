# EV-07 坐标兜底修复（部分推进，如实记录边界）

22 号文档 §7.2 登记的 EV-07 有两个独立缺陷。本轮推进了其中可确定修复的一部分，
另一部分与全链路验证按实情登记为未完成，不夸大。

## 已修复：MISSING_COORDINATE（坐标缺失）

**根因**：造数 `EventFactory` 的 8 类事件中，只有 `addGantryCapture` 往 payload 写 `lon`/`lat`；
其余 7 类（FeeRecord / ProvCapture / BorderWeighing / StationCapture /
StationEnter / StationExit / ServiceArea）不带坐标。`EnvelopeParser` 只读 payload 的
lon/lat，字典广播（`DictionaryBroadcastFunction`）解析失败时无坐标兜底 →
e2e-real 实测 `MISSING_COORDINATE` 3608 条。

**修复**：给其余 7 类事件的 payload 补 `lon`/`lat`（取设施对象坐标）。
- 安全性：`RawOdsJdbcSink` 按 `TableSchema` 从 `information_schema.columns` 自省列后
  只抽取同名列写盘（`schema.values(payload)`），payload 多出的 lon/lat 不会写进 ODS、
  不影响任何表结构。
- 单测 `EventFactoryCoordinateTest`（1 用例）扫描 400 趟行程，断言 8 类事件全部携带
  江西境内合法经纬度；flink 全模块 177 用例全绿（原 176 + 新增 1）。
- 证据：`coord-test.txt`、`EventFactory-diffstat.txt`、`EventFactoryCoordinateTest.java`。

## 仍未修复 / 未验证（如实登记）

1. **IMPLAUSIBLE_SPEED（跨设施时序物理不可达）未修**：e2e-real 实测 1744 条超速，
   根因是同一车牌跨设施/跨行程事件的 captureTime 取自 payload 不同时间字段
   （transtime / extime / snapshottime / headcapturetime），且时间未按距离下界反推。
   这是有状态 Flink 聚合 + 乱序事件的深层问题，22 号文档 §7.2 的完整方案
   （后续点时间取 `max(原时间, 前点时间 + 距离/最大速度)`）尚未实施。
2. **全链路 e2e-real 未重跑**：坐标修复经单测验证，但未重启完整 Flink/Kafka 栈
   + 全量重造数据后跑 e2e-real 确认 MISSING_COORDINATE 归零。
   内嵌 e2e（27 车 / 872 点）本就通过，不能直接外推到 5628 车的 real 场景。

本轮如实把 EV-07 的状态从「完全未动」推进到「坐标缺失已修并有单测、时序与端到端仍待办」，
不把单测通过表述为 e2e-real 转绿。
