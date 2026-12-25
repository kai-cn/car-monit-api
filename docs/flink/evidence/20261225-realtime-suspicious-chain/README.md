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
