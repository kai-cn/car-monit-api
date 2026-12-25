# 20261225 首页/大屏地图修复 + WSL produce 节拍造数轨迹验证 证据目录

对应报告：[44-首页大屏地图修复与WSL模拟器produce造数轨迹验证-20261225.md](../../../44-首页大屏地图修复与WSL模拟器produce造数轨迹验证-20261225.md)

## 目录内容

| 文件 | 说明 |
|---|---|
| `screenshots/01-login-to-index.png` | 浏览器 UI 登录 admin/Admin@2025- 后进入 `/index` |
| `screenshots/02-index-menu-dropdown.png` | `/index` 侧边菜单 + 路段下拉 86 项 + 底图瓦片 |
| `screenshots/03-index-map.png` | `/index` 首页地图（ArcGIS Online 底图） |
| `screenshots/04-bigscreen-map.png` | `/bigScreen` 大屏地图与面板 |
| `screenshots/05-routeinfo-trajectory.png` | `/car/routeinfo` 搜索新造车牌 `浙FFBN8N` 点选轨迹后画线 |
| `ui-summary.json` | 浏览器全流程自动化结果（菜单数/下拉项/画布/瓦片成功数/控制台错误） |
| `pg-counts-before.txt` / `pg-counts-after.txt` | produce 前后 PG 各表行数、新增轨迹统计 |
| `pg-sample-trails.txt` | 新增轨迹样例（真实收费站名/时间/点数/首点 JSON） |
| `api-carTrackQueryByCarNo-浙FFBN8N.json` | API `/base/sysutil/carTrackQueryByCarNo` 原始响应 |
| `api-summary.json` | API 响应摘要（25 点，lon/lat/devName 全非空） |
| `backend-listByCarByTime-浙FFBN8N.json` | backend `listByCarByTime` 原始响应 |
| `backend-summary.json` | backend 响应摘要（`raodTrailList` 1 条，`paths` 1527 点） |
| `backend-snapshotflow-list.json` | backend 门架牌识列表（total=2905，含经纬度） |
| `pacing-stats.json` | produce 每秒指标统计（稳态 45 条/s，CV=0.377） |
| `logs/produce-wsl.log` | WSL 模拟器 produce 完整日志 |
| `logs/produce-metrics.csv` | 模拟器每秒投递指标 CSV |
| `logs/flink-trail-job.log` | WSL Flink 轨迹作业日志（72 次 checkpoint） |
| `wsl-state-after.txt` | WSL 部署/进程/内存/Kafka 位点/Redis key/作业日志统计快照 |
| `scripts/frontend/map-fix.diff` | 前端 `mapBox.vue`/`mapText.vue` 修改 diff |
| `scripts/frontend/mapBaseLayer.js` | 新增底图源模块（公网 ArcGIS Online 默认 / `VUE_APP_MAP_TILE_MODE=jiangxi` 切回内网切片） |
| `scripts/backend_login.sh` | 通过验证码登录 backend 取 JWT（验证码从 WSL Redis 读取） |
| `scripts/wsl_start_flink_job.sh` | WSL 启动 Flink 轨迹作业（JobCli 本地 MiniCluster） |
| `scripts/wsl_run_produce.sh` | WSL 运行模拟器 `--mode=produce` 按业务节拍造数 |
| `scripts/wsl_stop_flink_job.sh` | 停止 Flink 轨迹作业 |
| `scripts/wsl_collect_evidence.sh` | 采集 WSL 侧运行态证据（只读） |
| `scripts/pg_counts.sql` / `pg_counts_after.sql` / `pg_sample_trails.sql` | PG 计数与轨迹抽样 SQL |
| `scripts/ui_full.js` | Playwright（playwright-core + 本机 Chrome）UI 全流程验证脚本 |
| `scripts/check_schema.sql` / `check_pw.py` / `tmp_set_admin_pw.sh` / `restore_admin_pw.sh` | 环境探测/临时改密与恢复脚本（密码已恢复原哈希） |
