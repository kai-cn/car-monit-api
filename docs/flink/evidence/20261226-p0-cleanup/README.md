# 20261226 P0 收尾实测证据（车牌颜色拆分 / 导出模板 / 头像 404）

## 1. 实测结论

| 层级 | 结果 | 证据文件 |
|---|---|---|
| 数据库重建与校验 | `validate_opt2.py` **284 passed / 0 failed**，切名完成并保留 10 张 `*_legacy` | `logs/01_rebuild_db.log`、`logs/validate_opt2.log`、`logs/db-state.txt` |
| API 内部端点（9902） | **29/29 passed / 0 failed**（新增「车牌原始值不带颜色后缀」断言） | `logs/api-internal-verify.log`、`api-internal-verify.json` |
| Backend（9989） | **33/33 passed / 0 failed**（新增列表/详情车牌颜色拆分、导出独立「车牌颜色」列、snapshotflow 无金额列复核） | `logs/backend-verify.log`、`backend-verify.json`、`backend-feerecords-export.xlsx`、`backend-snapshotflow-export.xlsx` |
| 前端浏览器（8080） | **13/13 passed / 0 failed**（新增车牌颜色独立列渲染、头像加载、零 4xx/5xx、零控制台错误） | `logs/frontend-verify.log`、`frontend-verify.json`、`screenshots/*.png` |
| 雪花 ID 单元测试 | **5/5 passed**（Java 8，2024 epoch / 1\|41\|10\|12） | `logs/snowflake-unit-test.log` |

## 2. 本轮修复验证点

### 2.1 车牌颜色拆分为独立字段（待办 P0-#1）

样例：`big_id=248429884211200000`，DB `plate=鲁H63V17`、`plate_color=1`（字典 `plate_color`：1=黄色）。

| 位置 | `vehicleplate` / 车牌号 | 颜色字段 | 说明 |
|---|---|---|---|
| DB `jl_data01.ods_lwzxsfsj_fee_records_01` | `鲁H63V17` | `plate_color=1` | 原始值 |
| API `/api/v1/internal/base/feerecords/{bigId}` | `鲁H63V17` | `plateColor=1` | 不再拼接后缀 |
| Backend `/base/feerecords/list`、`/base/feerecords/{bigId}` | `鲁H63V17` | `plateColorName=黄色`、`plateColorMark=null` | 独立字段，字典未命中时回退原码并标记 `UNKNOWN` |
| Backend `/base/feerecords/export` Excel | 车牌号=`鲁H63V17` | 车牌颜色=`黄色` | 模板新增 D 列「车牌颜色」，816 行均无 `_颜色` 后缀 |
| Frontend 基础-收费流水列表/详情 | 车牌号=`鲁H63V17` | 车牌颜色=`黄色` | 表头新增「车牌颜色」列，详情新增独立描述项 |

### 2.2 snapshotFlow 导出模板（待办 P0-#2）

经查 `ods_rt_szdn_snapshot_flow_addcode`、`..._stationcapture_addcode`、`..._provcapture_addcode` 三张抓拍表均**不存在任何金额类列**（`fee|amount|money|price|pay` 匹配 0 列，见 `logs/db-state.txt`），`snapshotFlow.xlsx` 维持原 9 列模板为正确行为，无需追加金额列；已加入自动化断言防回归。

### 2.3 头像 404（待办 P0-#3）

- 根因：复现库 `carmonit.sys_user.admin.avatar` 仍指向历史上传文件 `/profile/avatar/2025/12/04/blob_20251204100516A002.jpeg`，该文件不在复现环境上传目录，前端直接请求导致 5 次 404。
- 修复：
  1. 前端 `RightMenu` 头像改为响应式 `computed`，并增加 `@error` 回退默认头像 `src/assets/images/profile.jpg`（即使后端文件缺失也不再破图）。
  2. 复现种子 `deploy/repro/seed_carmonit.py` 清空 admin 历史头像路径，前端直接走默认头像。
- 实测：`avatar={src:/static/img/profile.473f5971.jpg, complete:true, width:198}`，`bad_responses=[]`，`console_errors=[]`。

## 3. 一键复现（从零重建容器、库、构建、三服务与实测）

```bash
cd /workspace/car-monit-api
bash deploy/repro/00_start_containers.sh   # PG18:5433 + Redis 6379 + Redis Cluster 7000/7001/7002
bash deploy/repro/01_rebuild_db.sh         # jl_data01(opt2 切名后) + carmonit + ctl + dim_plate_color + 轨迹夹具
bash deploy/repro/10_start_services.sh     # 构建并启动 api:9902 / backend:9989 / front:8080
OUT_DIR=/workspace/car-monit-api/docs/flink/evidence/20261226-p0-cleanup \
  bash deploy/repro/40_run_evidence.sh     # 29 + 33 + 13 项实测 + 雪花单测
```

> 本轮实际执行即上述顺序（先 `01` 重建、再 `10` 启动、最后 `40` 出证据），全部退出码 0。

## 4. 文件清单

| 路径 | 说明 |
|---|---|
| `scripts/` | 本轮 `deploy/repro/` 全量脚本副本（00/01/10/20/21/30/40 + seed/copy/init） |
| `logs/01_rebuild_db.log` | 从基准 dump 重建 + 迁移 + 校验 + 切名 + 种子全量日志 |
| `logs/validate_opt2.log` | 迁移校验 `284 passed / 0 failed` 完整输出 |
| `logs/db-state.txt` | 9 表行数、legacy 表、字典、余额列最大值、抓拍表无金额列、金额分样例、admin 头像 |
| `logs/api-internal-verify.log`、`api-internal-verify.json` | API 29 项实测 |
| `logs/backend-verify.log`、`backend-verify.json` | Backend 33 项实测 |
| `logs/frontend-verify.log`、`frontend-verify.json` | 前端 13 项实测（含请求/控制台记录） |
| `logs/snowflake-unit-test.log` | 雪花 ID 单测 5/5 输出 |
| `logs/api-service.log`、`logs/backend-service.log`、`logs/frontend-devserver.log` | 三服务运行日志 |
| `backend-feerecords-export.xlsx`、`backend-snapshotflow-export.xlsx` | 真实导出文件 |
| `screenshots/` | 首页、门架牌识、收费流水、基础收费流水、收费站出口 5 张截图 |
