# 20261225 opt2 表结构 + 雪花 ID + 收费金额「分」口径端到端实测证据

## 1. 实测结论

| 层级 | 结果 | 证据文件 |
|---|---|---|
| 数据库迁移与校验 | `validate_opt2.py` **284 passed / 0 failed**；`004_cutover.sql` 切名完成（10 张 `*_legacy` 备份） | `logs/db-state.txt` |
| API 内部端点（9902） | **28/28 passed / 0 failed** | `logs/api-internal-verify.log`、`api-internal-verify.json` |
| Backend（9989） | **31/31 passed / 0 failed**（含 2 个 Excel 导出、金额分列、轨迹链路） | `logs/backend-verify.log`、`backend-verify.json`、`backend-feerecords-export.xlsx`、`backend-snapshotflow-export.xlsx` |
| 前端浏览器（8080） | **11/11 passed / 0 failed**（Playwright 真机登录、4 个业务页面、日期筛选、代理详情） | `logs/frontend-verify.log`、`frontend-verify.json`、`screenshots/*.png` |
| 雪花 ID 单元测试 | `SnowflakeIdGeneratorTest` **5/5 通过**（Java 8，2024 epoch / 1\|41\|10\|12） | `logs/snowflake-unit-test.log` |

金额分口径实测样例（`big_id=248429884211200000`，车牌 `鲁H63V17`）：

| 位置 | `fee` | `pay_fee` | `discount_fee` | `trans_fee` | `bigId` 类型 |
|---|---|---|---|---|---|
| DB `jl_data01.ods_lwzxsfsj_fee_records_01` | 694 | 730 | 36 | 0 | `int8` |
| API `/api/v1/internal/base/feerecords/{bigId}` | 694 | 730 | 36 | 0 | string |
| Backend `/base/feerecords/{bigId}` | 694 | 730 | 36 | 0 | string |
| Backend `/base/feerecords/export` Excel | `费用(分)=694` | `应收金额(分)=730` | `优惠金额(分)=36` | `卡面扣费金额(分)=0` | — |

## 2. 一键复现（从零重建容器、库、代码构建、三服务与实测）

```bash
cd /workspace/car-monit-api
bash deploy/repro/00_start_containers.sh   # PG18:5433 + Redis 6379 + Redis Cluster 7000/7001/7002
bash deploy/repro/01_rebuild_db.sh         # jl_data01(opt2 切名后) + carmonit + ctl + dim_plate_color + 轨迹夹具
bash deploy/repro/10_start_services.sh     # 构建并启动 api:9902 / backend:9989 / front:8080
bash deploy/repro/40_run_evidence.sh       # 28 + 31 + 11 项实测 + 雪花单元测试
```

单独重跑某项：`python3 deploy/repro/20_verify_api_internal.py`、`21_verify_backend.py`、`30_verify_frontend.py`。

> `01_rebuild_db.sh` 会 `DROP SCHEMA jl_data01 / carmonit`，仅用于复现环境；切名后如需重跑 `migrate_opt2.py`，必须先恢复 `jl_data01` 基准 dump（脚本已内置）。

## 3. 文件清单

| 路径 | 说明 |
|---|---|
| `scripts/00_start_containers.sh` | Docker 容器与 Redis 集群初始化 |
| `scripts/01_rebuild_db.sh` | 从 `docs/jl_data01-26-11-30.sql` + PG18 shim 重建 opt2 库与 carmonit 库 |
| `scripts/00_init_ctl_dim.sh`、`dim_plate_color.sql` | 补建 `ctl` schema 与 `jl_data01.dim_plate_color` |
| `scripts/seed_carmonit.py`、`copy_dict_tables.py` | `carmonit` 9 张系统表种子、管理员密码、字典与主数据拷贝 |
| `scripts/10_start_services.sh` | JDK21/JDK8/Node14 构建并启动三服务 |
| `scripts/20_verify_api_internal.py` | API 鉴权矩阵、9 列表/详情、导出、金额分、轨迹链路 |
| `scripts/21_verify_backend.py` | 列表/详情/字段映射/Excel 金额分列/轨迹链路 |
| `scripts/30_verify_frontend.py` | Playwright 登录、页面渲染、日期筛选、代理详情与截图 |
| `scripts/40_run_evidence.sh` | 汇总执行以上脚本并输出日志 |
| `logs/build-api.log`、`logs/build-backend.log` | Maven 构建日志 |
| `logs/api-service.log`、`logs/backend-service.log`、`logs/frontend-devserver.log` | 服务运行日志 |
| `logs/db-state.txt` | 表行数、284 项校验汇总、雪花 ID 样例与解码、金额分样例、legacy 保留表 |
| `screenshots/` | 首页、门架牌识、收费流水、基础收费流水、收费站出口页面截图 |

## 4. 已知非本次问题（如实记录）

- 前端 `vehicleplate` 仍会显示 `鲁H63V17_黄色`（`OdsLwzxsfsjFeeRecords01Controller.enrich` 将字典色码拼到车牌后），属既有展示口径。
- `snapshotFlow.xlsx` 导出模板仍为原有 9 列，未含金额列；本次仅对 `feeRecords.xlsx` 补齐 4 个「(分)」金额列。
- 后台菜单头像 404 资源加载在浏览器控制台出现 5 次，与本次改动无关。
