# 20261226 39 号设计落地与 enter/exit 金额「分」实测证据

> 对应设计：`docs/flink/39-opt2省略与疑似遗漏字段重设计.md`；交接说明：`docs/flink/51-opt2-39号设计落地与enter-exit金额分-20261226.md`。
> 任务范围：完成 39 号设计的表落地与代码改造，明确 `enter`/`exit` 金额单位为**分**（原值整数化，不 ×100/÷100），全部实测并归档证据。

## 1. 实测结论

| 层级 | 实测结果 | 证据文件 |
|---|---|---|
| 数据库从零重建 + 迁移 + 校验 + 切名 | `validate_opt2.py` **312 passed / 0 failed**（原 284 + 新增 28 项 enter/exit/ext 分口径校验），10 主表 + 4 ext 表切名成功 | `logs/01_rebuild_db.log`、`validation_report.json`、`logs/db-state.txt` |
| enter/exit 金额「分」口径 | 列类型均为 `integer`（分）；`enter.trans_fee`、`exit.fee/pay_fee/trans_fee/discount_fee`、4 个 `exit_ext` 金额列逐行一致/合计守恒/最大值一致/源数据无小数 | `enter_exit_fen_stats.txt`、`logs/db-state.txt` |
| API 内部端点（9902） | **38/38 passed**（新增 39 号主表补列、4 张 ext 表、场景码反查、enter/exit 分等 9 项断言） | `logs/api-internal-verify.log`、`api-internal-verify.json` |
| Backend（9989） | **38/38 passed**（新增 39 号字段透出与 enter/exit 分断言 5 项） | `logs/backend-verify.log`、`backend-verify.json`、`backend-feerecords-export.xlsx` |
| 前端浏览器（8080） | **15/15 passed**（出口列表/详情金额标签 `(分)`、39 补列、详情真实数据回显、零 4xx/5xx、零控制台错误） | `logs/frontend-verify.log`、`frontend-verify.json`、`screenshots/*.png` |
| Flink codec v2 单测 | `TrailPointBinaryCodecTest` **5/5 passed**（Python 向量逐字节一致、v1 兼容、坐标回退/状态扩展位/异常输入） | `logs/flink-sink-live-it.log` |
| Flink 轨迹 Sink 真实库集成测试 | `TrailFittingJdbcSinkLiveIT` **2/2 passed**（真实 PG 写入/幂等重写/跨月 D 事件/SQL 解码函数回读/5 条迁移行 Java 重编码逐字节一致） | `logs/flink-sink-live-it.log` |
| 雪花 ID 单元测试（Backend） | **5/5 passed** | `logs/snowflake-unit-test.log` |

## 2. 39 号表落地核对

- 主表补 18 列已在 `traffic.jl_data01` 生效（列数实测）：
  addcode 27、prov 44、station 23、fee 41、enter 20、exit 34、weight 25、cxzt 16、trail 19。
- 4 张 `*_ext` 扩展表与行数（与基准行数一致）：`prov_ext` 356、`fee_ext` 1,016、`enter_ext` 317、`exit_ext` 270。
- `zdata_trail_fitting` 为 19 列 opt2 结构（`big_id` 雪花 PK、`cid` bytea、`trailpoints_bin` bytea、`plate` 无颜色后缀）。
- `opt2_code_map` 新增 `outbox_table='zdata_trail_fitting'`（code=2，供 Flink 轨迹 outbox 写入与 API Relay 解析）。

### 2.1 enter/exit 金额分口径（用户 2026-12-26 确认）

基准数据实测金额为**分值原值**（例：exit 某行 `fee=1425`、`pay_fee=1511`、`discount_fee=86`，fee_mileage≈25.5 km），
并非「元」；若按元解释单公里费用将高达约 61 元/km，明显不合理。因此**不做 ×100 或 ÷100**，只做显式 `round(col)::integer` 整数化并标注分单位：

- 主表：`enter.trans_fee`、`exit.fee/pay_fee/trans_fee/discount_fee`（`003_transform_ods.sql`、`006_column_comments.sql` 注明单位分）。
- 扩展表：`exit_ext.obu_total_amount / obu_total_discount_amount / prov_fee / short_fee`（006 注释注明分）。
- 非金额列不改：`fee_mileage`（里程）、`feerate`（`round(x*10000)` 占比缩放）保持原口径。
- 校验：`validate_opt2.py` 新增 16b（enter/exit 各金额列逐行 `round` 相等、sum 守恒、max 一致、legacy 无小数，共 20 项）与 16c（exit ext 4 个金额列逐行相等 + sum 守恒，共 8 项），合计新增 **28 项**，迁移校验由 284 → **312**。

## 3. 代码改造清单与实测

### 3.1 API（`car-monit-api/pro-business-api`）

- 主 Mapper XML 与 4 张 `*_ext` JOIN、39 号新列读写列名此前已在 `878563f9` 适配；本轮通过 38 项 API 实测逐字段与 DB 核对确认全部生效。
- 本轮修正：`terminal_no`/`terminal_trans_no` 由 `bigint` 转回 hex 展示时补前导零（`lpad(upper(to_hex(...)), 12/8, '0')`），
  与 legacy 12 位/8 位 hex 编码一致（否则 `003D65A4` 显示成 `3D65A4`）；查询条件同步支持大小写与前导零规范化。

### 3.2 Backend（`car-monit-backend`）

- `OdsLwzxsfsjFeeStationExit01`：`0BU 总累计交易金额(分)` 补 `(分)`；`provfee` 原生成器占位标签 `${comment}`（含非法 `readConverterExp`）改为 `本省费用(分)`。
- 其余 enter/exit 金额 `@Excel` 标签此前已是 `(分)`，本轮 21 脚本实测确认。

### 3.3 Frontend（`car-monit-front-new`）

- `src/views/base/feestationexit/index.vue`：
  - 列表与搜索表单金额标签补 `(分)`：`0BU 总累计交易金额(分)`、`OBU累计优惠后通行费金额(分)`、`最短收费金额(分)`、`本省费用(分)`（清理 `$column.columnComment` 占位）；
  - `handleView` 主键参数由不存在的 `row.id` 改为 `row.bigId || row.id`（修复详情弹窗查不到数据）。
- `src/views/base/feestationexit/index-form.vue`：
  - 详情描述项金额标签补 `(分)`，清理 `${column.columnComment}` 占位为 `本省费用(分)`；
  - 修复代码生成器遗留的 `$column.dictTypeCamelCaseDictList` 未定义引用（改为本地 `dictTypeCamelCaseDictList` 计算属性），消除打开详情时的 Vue 渲染异常与控制台报错。
- 注：前端目前没有入口站流水页面（后端 `feeStationEnter` 接口与实体已具备），故前端只覆盖出口页。

### 3.4 Flink（`car-monit-api/car-monit-flink`）

- 新增 `TrailPointBinaryCodec`（`flink-trail-common/.../codec/`）：
  - `encodeV2`/`decodeV2`：opt2 codec v2 二进制格式（首字节 `0x02`、点数、dt zigzag varint、16B uuid、loc uvarint、lon/lat 相对 zigzag varint、speed 字节、packed state/direction/flags），与 Python `migrate_opt2.py` 逐字节一致；
  - `encodeV1`/`decodeV1`/`decodeAny`：兼容 v1 41B/点旧行，按首字节版本分发；
  - `encodeTrailPointsV2(List<TrailPoint>, LocationResolver)`：把实时 JSON 轨迹点转为 v2 字节，支持 `dim_location` 位置解析、缺坐标回退、`stateType` → 6 类状态索引扩展位编码；`parseUuid16`/`parseHexBytes` 工具。
- 改造 `TrailFittingJdbcSink`（`flink-trail-job`）为写 opt2 表：
  - 目标表列改为 opt2 19 列：`big_id`（Java 雪花生成器，workerId=subtask）、`extime/entime`、`en_station_id/ex_station_id`（按 `dim_toll.toll_code` 映射 `toll_id`）、`en_lane_id/ex_lane_id`（车道编码末两位）、数值车种/车型/轴数/重量、`trail_type`、`point_count`、`plate`（去 `_颜色` 后缀截 16 字符）、`trailpoints_bin`（codec v2 字节）、`cid`（bytea）；
  - 删除 legacy 列存「冷热分界」窗口裁剪逻辑（opt2 分区全部为行存 heap，旧逻辑会把 `hotUpper` 卡在 legacy 最大分区日，导致 default 分区新数据删不干净而重复）；
  - `search_sync_outbox` 改 opt2 13 列结构：`id` 雪花、`table_name/op/status` 取 `opt2_code_map` 码值（`zdata_trail_fitting`=2、`U`=2/`D`=3、`PENDING`=0）、`event_id` 由幂等键生成确定性 UUID、`pk`=cid hex、跨月修订写 op=D 事件；重连语句同步更新。

### 3.5 本次未纳入改造的部分（如实记录）

- `RawOdsJdbcSink` / `TableSchema`（Kafka 原始流水按旧列名自省直写 ODS 表）与 `ods_raw_event_archive` 旧列结构未适配 opt2；
  若直接拉起消费 Kafka 全链路写 ODS，仍需补一层「legacy payload 键 → opt2 列/码表」映射。本轮对 Flink 的验证采用**直接实例化改造后的 `TrailFittingJdbcSink` 对真实 PG 库做集成测试**，未拉起 Kafka/MiniCluster 全链路。
- `flink-trail-tools`（`TrailVerifier`/`ConsistencyCli`/`DbCompatCli` 等）与 `flink-trail-cdc` 的 `OutboxRelay` 仍按 legacy 表结构查询（非 39 号交接指定的 `TrailFittingJdbcSink`/codec v2 范围）；生产 ES 同步走 API 侧 `OutboxRelayService`（已适配 opt2）。

## 4. 一键复现

```bash
cd /workspace/car-monit-api
# 0) 确保 PG18(5433) / Redis 容器在运行，三服务未占用端口
bash deploy/repro/01_rebuild_db.sh         # 从零恢复 dump → 迁移 → 312 项校验 → 切名 → carmonit 种子
bash deploy/repro/10_start_services.sh     # 构建并启动 api:9902 / backend:9989 / front:8080
OUT_DIR=$PWD/docs/flink/evidence/20261226-opt2-39-landing \
  bash deploy/repro/40_run_evidence.sh     # API 38 + Backend 38 + 前端 15 + 雪花单测

# Flink codec v2 单测 + 真实 PG 集成测试（独立运行，不依赖 Kafka）
cd car-monit-flink
JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
  mvn -pl flink-trail-job -am test \
  -Dtest=TrailFittingJdbcSinkLiveIT,TrailPointBinaryCodecTest \
  -Dpg.live=true -Dsurefire.failIfNoSpecifiedTests=false
```

## 5. 文件清单

| 路径 | 说明 |
|---|---|
| `logs/01_rebuild_db.log`、`validation_report.json`、`logs/db-state.txt` | 从零重建、迁移、312 项校验与切名证据 |
| `enter_exit_fen_stats.txt` | enter/exit 金额列类型与分值合计/最大/非空统计、ext 行数、列数 |
| `logs/api-internal-verify.log`、`api-internal-verify.json` | API 38 项实测 |
| `logs/backend-verify.log`、`backend-verify.json`、`backend-*-export.xlsx` | Backend 38 项实测与导出文件 |
| `logs/frontend-verify.log`、`frontend-verify.json`、`screenshots/` | 前端 15 项实测与 6 张截图（含出口详情弹窗） |
| `logs/flink-sink-live-it.log` | Flink codec v2 单测 5 项 + 真实 PG Sink 集成测试 2 项 |
| `logs/snowflake-unit-test.log` | 雪花 ID 单测 |
| `logs/*-service.log`、`logs/frontend-devserver.log` | 三服务运行日志 |
| `scripts/` | 本轮 `deploy/repro/` 实测脚本副本 |
