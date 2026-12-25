# 20261225 实时轨迹与可疑车辆 API→backend 链路修复 证据目录

对应报告：[45-实时轨迹与可疑车辆API到backend链路修复-20261225.md](../../../45-实时轨迹与可疑车辆API到backend链路修复-20261225.md)

## 文件清单

| 文件 | 说明 |
|---|---|
| `pg-final-state.txt` | 最终 PG 状态：3 辆测试重点车辆状态/坐标、car_info 总计、car_suspicious 580 行（含测试车）、3 条测试抓拍行、dirty 表仍存在 |
| `backend-carlocation.json` | backend `/manager/bigScreen/carLocation` 返回 3 辆在线重点车辆（lon/lat） |
| `backend-listByCarByTime-ff.json` | backend `listByCarByTime?plateKey=浙FFBN8N` 返回 API 轨迹（`raodTrailList` 1 条） |
| `screenshots/05-routeinfo-trajectory-after-fix.png` | 修复后 `/car/routeinfo` 搜索并点选 `浙FFBN8N` 画线（首屏空查询已返回空页不报错） |
| `screenshots/06-index-realtime-markers.png` | 首页地图显示 3 个实时重点车辆点位 |
| `screenshots/07-bigscreen-realtime-markers.png` | 大屏地图显示 3 个实时重点车辆点位 |
| `logs/backend-chain.log` | backend 日志摘录：TrackTask 实时/可疑任务、`syncSuspiciousCarTask` 200 |
| `logs/api-recent.log` | API 重启后错误日志摘录（仅既有 `dim_plate_color` 缺失，无 ClassCastException） |
| `scripts/api-chain-fix.diff` | API `SysUtilServiceImpl.java` 改动 diff |
| `scripts/backend-chain-fix.diff` | backend 3 个文件改动 diff |
| `scripts/wsl_deploy_api_backend.sh` | 构建产物部署 WSL + systemd 重启脚本 |
| `scripts/seed_test_cars.py` | 复制模板插入 3 辆实时轨迹联调测试重点车辆（remark 标记） |
| `scripts/seed_suspicious_snapshot.py` | 插入 3 条黄色车牌无流水抓拍测试行（big_id 90000000000000025xxx） |
| `scripts/cleanup_test_data.sql` | 可选清理测试数据 SQL |
| `scripts/check_chain_redis.sh` | 检查 car_list_jc 与 car_curent_trail key |
| `scripts/inspect_curent_trail.sh` | 解析 `car_curent_trail:浙FFBN8N`（25 点/真实站名/经纬度） |
| `scripts/run_suspicious_api.sh` | 触发 API 可疑车任务并观察 Redis key |
| `scripts/final_state.sql` | 最终状态核对 SQL |
| `scripts/overlap_plates.sh` / `inspect_redis.sh` / `inspect_live_points.sh` | 排查期 Redis key 格式/车牌交集探测脚本 |

---

## 第三轮新增（对应 46 号报告：假门架设备名、可疑车列表、大屏预警 car-warning）

对应报告：[46-假抓拍设备名修复与可疑车大屏预警接口数据生成验证-20261225.md](../../../46-假抓拍设备名修复与可疑车大屏预警接口数据生成验证-20261225.md)

| 文件 | 说明 |
|---|---|
| `verify-endpoints.json` | 三接口端到端结果：`changeTrailInfo` 25 点 0 假设备名；`carWarning` `X-Data-Source=API` 100 条且 100 条有 `plateColor`（按 `浙FFBN8N` 过滤 2 条）；`suspicious/list` `total=578` 无空车牌 |
| `ui-verify-latest.json` | 浏览器 UI 实测：可疑车默认昨日窗口 `total=0`、放宽至 `2026-12-22~2026-12-26` 后 `total=515`；`routeinfo` 地图 `olMapMarkers` 0 假设备名；大屏「重点关注车辆预警」面板渲染 100 行 |
| `pg-es-final-state-r3.txt` | PG 最终计数（`car_suspicious` 有效 579、其中未核实且 12-22~12-25 的 515；`car_warning_info` 1,630）与 ES `car-warning` 计数/模板状态 |
| `screenshots/08-suspicious-list.png` | `/check/suspicious` 可疑车辆表格有真实车牌/门架/逃费标签数据 |
| `screenshots/09-routeinfo-changeTrailInfo-ui.png` | `/car/routeinfo` 搜索 `浙FFBN8N` 点选轨迹后的轨迹线、点位与右侧真实门架名称时间线 |
| `screenshots/10-bigscreen-carWarning-ui.png` | `/bigScreen` 大屏地图、统计卡片及底部「重点关注车辆预警」100 条预警渲染 |
| `logs/envelope-parser-test.log` | `EnvelopeParserTest` 单测输出（7 tests, 0 failures, BUILD SUCCESS） |
| `logs/flink-replay-check.log` | Flink 回放进程、r1 消费组位点（1497/1663/2003/1504 LAG=0）、PG/Redis `gantrycapture:` 残留为 0 检查输出 |
| `scripts/api-fake-gantry-car-warning-fix.diff` | `EnvelopeParser.java` + `EnvelopeParserTest.java` + `SysUtilServiceImpl.java` + `CarWarningBackfillService.java` + `TrafficEsIndexService.java` + `TrafficAdminV3Controller.java` + `wsl_start_flink_job.sh` 本轮 diff |
| `scripts/backend-suspicious-list-fix.diff` | `CarSuspiciousMapper.xml` 过滤空 `car_no` 与 `order by t.out_time desc nulls last,t.id` diff |
| `scripts/wsl_replay_flink_job.sh` | 停旧 Flink、替换新 jar、新消费组 `flink-trail-wsl-20261225-r1` 从 earliest 回放并等待 LAG 清零 |
| `scripts/check_replay_result.sh` | 回放结果检查（PG `trailpoints` 含 `gantrycapture:` 行数、Redis Lua EVAL 全量扫描 `trail:live`、Flink checkpoint 数） |
| `scripts/rebuild_car_warning_es.sh` | 部署新 API jar 后删除旧动态映射 `car-warning`，bootstrap 幂等写模板建索引并全量回灌，refresh 后直连 API 抽查 |
| `scripts/wsl_deploy_api_only.sh` / `wsl_deploy_backend_only.sh` | 单服务 jar 拷贝与 systemd 重启并等待健康检查通过（避免整脚本超时） |
| `scripts/verify_endpoints_and_trail.py` | backend 登录后依次测 `changeTrailInfo`、`syncCurrentTrack`、回灌（含 `_refresh`）、`carWarning`（含响应头 `X-Data-Source`）、`suspicious/list` |
| `scripts/ui_verify_latest.js` | Playwright + 系统 Chrome 浏览器端三页面 UI 实测与截图脚本（依赖 `C:/Users/abelz/AppData/Local/Temp/pw-tools/node_modules/playwright-core`） |
