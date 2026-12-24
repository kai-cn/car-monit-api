# 证据目录说明（2026-12-24 produce 真实频率造数与实机轨迹验证）

对应设计/验证报告：[../../42-produce真实频率造数与实机轨迹验证-20261224.md](../../42-produce真实频率造数与实机轨迹验证-20261224.md)

## 最快查看路径

1. 前端画线对比截图：
   - `screenshots/01-routeinfo-before-click.png`：搜索到轨迹但点击前，地图无轨迹线；
   - `screenshots/02-routeinfo-line-drawn.png`：点击后画出轨迹线、点位与起终点；
   - `screenshots/03-runtime-new-plate-trajectory.png`：服务运行期间由 `--mode=produce` 新造车牌 `闽BT6J2U` 的实时轨迹画线；
   - `screenshots/04-gantry-snapshotflow-list.png`：门架牌识查询页正常列出 Flink 入库流水。
2. 节拍 A/B 数据：`ab-comparison.json`、`rate-baseline.json`、`rate-paced.json`、`produce-pacing-run2.csv`。
3. Flink 落库统计：`pg-counts-run2.txt`、`pg-counts-final.txt`（`trail_envehicleid_blank = 0`）。
4. 接口/浏览器断言汇总：`final-ui-summary.json`、`api-carTrackQueryByCarNo.json`、`backend-changeTrailInfo.json`。
5. 测试日志：`mvn-full-tests.log`、`mvn-tests-1.log`、`daemon-running-sample.log`（常驻 produce 每 5s 新增 10 趟精确节拍）、`demo-mode-test.log`（demo 模式隔离库实测）。

## 复现脚本与说明

- `scripts/KafkaRateProbe.java`：按 Kafka 消息 `timestamp` 统计 100ms/1s 桶投递速率 CV 与峰值倍数。
- `scripts/mock_road_path.py`：与 `RoadPathApi` 契约一致的本地路网路径桩（本沙箱无外部路网路径服务，用它验证 `getCarGeometryByPlanNew` 主链路；同时已播种 `carmonit.geometry` 兜底）。
- `service-commands.txt`：全部实机组件的启动参数、环境变量与测试账号说明。


## 补充：API 与 backend 机器鉴权链路修复（2026-12-24 晚）

`auth/` 子目录保存了 `TRAFFIC_AUTH_ENABLED=true` 且配置统一 `TRAFFIC_INTERNAL_TOKEN` 后的实测证据（接口鉴权矩阵 `auth-matrix.json`、RestTemplate/Forest 调用响应、大屏检查、浏览器截图及两侧测试日志），详见 `../../43-api与backend鉴权链路修复-20261224.md`。
