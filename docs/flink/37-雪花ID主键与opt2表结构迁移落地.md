# 37 雪花 ID 主键 + opt2 表结构迁移落地（WSL cmt-pg18 实机）

> @description 在 WSL `cmt-pg18`（PostgreSQL 18.7 + Citus 14.2）的 `traffic.jl_data01` 上，以
> `docs/jl_data01-26-11-30.sql` 为基准数据，完成「雪花 big_id 物理主键 + opt2 表结构」的 DB 侧迁移落地：
> 重建 schema、恢复 dump、修正 36 号文档 B1~B7 阻塞、建 8 张字典表与枚举码表、生成 6,890 个雪花 ID 并记录映射、
> 逐表转换（含轨迹 codec v2 / 称重轴重二进制 / Outbox）、127 项校验、切名与回滚演练。
> @author WorkBuddy AI
> @date 2026-12-24 13:40:00
> @usage 交接/复现先读 §0、§4 踩坑、§5 复现；脚本在 `pro-business-api/src/main/resources/sql/opt2/`，
> 证据在 `docs/flink/evidence/20261224-opt2-migration/`。
> @dependencies [36-表结构迁移工作量评估与落地方案.md](36-表结构迁移工作量评估与落地方案.md)、
> [18-主键与分布式ID设计.md](../unified-platform/v1.0/18-主键与分布式ID设计.md)、
> [33-流水表与轨迹表全链路优化v2-25M实测.md](33-流水表与轨迹表全链路优化v2-25M实测.md)、
> [审查报告](../reviews/2026-12-20-unified-lakehouse-v1-审查报告.md)

---

## 0. 结论摘要

1. **迁移已在 WSL `cmt-pg18` 实机落地并切名生效**：`traffic.jl_data01` 的 10 张 legacy 表（6,890 行 / 480 列）
   已转换为 opt2 表（6,890 行 / 244 列）+ 新建 `ods_raw_event_archive`（0 行 / 14 列），
   原表以 `*_legacy` 保留可回滚；**127 项校验全部通过（0 失败）**。
2. **雪花 ID 成为 11 张 opt2 表的物理主键**：布局与 18 号文档/四端生成器一致
   （`1|41|10|12`，epoch=1704067200000）；迁移按事件时间升序分配（`worker_id=0`，同毫秒序列自增），
   6,890 条旧键→新 ID 全量落在 `opt2_id_map`；`prov.guid` 实测 356 行仅 354 个 distinct，因此只保留 `datauuid` 唯一。
3. **36 号文档 6 类阻塞（B1~B7）均有落地决策**：轨迹按 `extime` 日分区且 `PK(big_id, extime)` +
   `UNIQUE(cid, extime)`；enter/exit `terminal_no/terminal_trans_no` 改 `bigint`（hex→bit(48) 可逆）；
   `fee.rate_version` 用 `smallint` + `opt2_code_map` 无损映射 4 个含竖线原值；`weight` 非数字码走码表；
   outbox 统一 13 列 + `status smallint(0=PENDING)` + 部分索引，payload 保持原样（v4 改名延期）；
   新建 archive；`dim_service_area` 补 `service_code`、`weight.location_id` 改 `integer`。
4. **字典与未映射可追溯**：8 张 `dim_*` 共 5,863 行（road 43 / section 87 / org 481 / toll 912 /
   gantry 1,551 / service_area 109 / obu 382 / location 2,298）；`opt2_unmapped` 登记 6 类脏/占位数据
   （exit `entollstationid` `-1`×200、`0`×1；prov `gantryid` `G0001/G0002`×353；weight 脏车牌×200）。
5. **轨迹 codec v2 逐点回环通过**：682 行 / 11,139 点全部解码一致（0 坏行 / 0 坏点）；
   JSON 文本数组 3,487,456 B → `trailpoints_bin` 302,176 B（**8.66%，313.09 → 27.13 B/点**）。
6. **小数据量下分区开销需如实看待**：轨迹 60 个日分区 × 5 索引共 5.50 MB，大于 legacy 单表 1.53 MB；
   10 张表合计 opt2 10.34 MB vs legacy 8.14 MB（outbox payload 未压缩仍是 3.1 MB 大头）。
   **opt2 的体积/写入收益要到生产量级才显现**（见 33/35 号文档 25M 实测），本轮只验证结构与正确性。
7. **踩坑 14 条已记录**（§4），其中影响面最大的：openGauss dump 的 `int1`/`pg_systimestamp()` 在 PG18 不存在、
   IPv4 存 int4 溢出（172.x 变负）、`prov.guid` 重复、切名时 psycopg 事务持锁导致 ALTER 挂起、
   PG 标识符 63 字节截断、轨迹点缺经纬度需字典回填 + 缺失标志位。

---

## 1. 范围、环境与口径

| 项 | 取值 |
|---|---|
| 宿主 / WSL | Windows 11 + WSL2 `openEuler-24.03-LTS-SP4` |
| 数据库 | 容器 `cmt-pg18`（`car-monit/pg18-citus:14.2`），PostgreSQL 18.7 + Citus/columnar 14.2，`--network host`，`127.0.0.1:5433` |
| 库 / schema | `traffic` / `jl_data01`（库内另有 `carmonit` schema，已确认对 `jl_data01` 无依赖） |
| 参数 | `shared_buffers=4GB`、`maintenance_work_mem=1GB` |
| 输入数据 | `docs/jl_data01-26-11-30.sql`（SHA256 `F7B9DEF7…7B04E3`，28,955,757 B，56 表 / 20,344 行） |
| 迁移范围 | **DB 侧**：DDL 修正、字典/码表、雪花 ID 分配与映射、数据转换、校验、切名/回滚演练 |
| 不在范围 | Java/Flink/MyBatis 读写代码改造、ES payload v4、生产在线双写/分批回填（见 §7） |

> 迁移前 `traffic.jl_data01` 为旧 benchmark 残留（33 表，`ods_rt_szdn_snapshot_flow_addcode` 1 亿行 / 19 GB）。
> 按用户授权先 `DROP SCHEMA jl_data01 CASCADE` 清理，再从基准 dump 重建（前态快照见证据 `00_pre_*.txt`）。

---

## 2. 目标设计（落地口径）

### 2.1 雪花 ID 主键

- 布局：`1 bit 符号(0) | 41 bit 毫秒(epoch=1704067200000) | 10 bit worker_id | 12 bit 序列`。
- 物理主键：10 张表 `big_id bigint`（outbox 沿用 `id bigint`）；`zdata_trail_fitting` 为 `(big_id, extime)`。
- 业务键保留：`datauuid`（addcode/prov/station/weight/cxzt）、`guid`（prov 不唯一）、`(cid, extime)`（trail）、
  `event_id`（outbox/archive）。
- 迁移分配规则（`migrate_opt2.py`）：按各表事件时间升序、同时间按旧键排序；`worker_id=0`；
  同毫秒序列自增，>4095 逻辑时间 +1ms（本轮未触发，最大序列 2,155 来自 outbox 2,156 行同毫秒）；
  legacy timestamp 无时区按 `Asia/Shanghai` 解释；空事件时间用 fallback（addcode 36 行 `2025-01-01`、cxzt `2025-10-23`）。
- 映射：`opt2_id_map(table_name, old_key, new_big_id, reason)` 6,890 行；`opt2_id_alloc` 为迁移期分配表。
- DB 侧仅提供 `opt2_snowflake_encode/decode` 用于校验/排查；运行时发号仍由四端生成器负责（18 号文档）。

### 2.2 与 `car-monit-flink/deploy/sql/opt2/` 的差异（B1~B7 处置）

| 阻塞 | 处置（详见 `pro-business-api/src/main/resources/sql/opt2/README.md`） |
|---|---|
| B1/B2 | 影子表列名/列序为 legacy→opt2 映射后的最终形态；读写代码改造不在本轮 |
| B3 | 轨迹按 `extime` 日分区（按基准 extime 范围自动建 59 个日分区 + default，共 60 个），`PK(big_id, extime)` |
| B4 | 保留 `UNIQUE(cid, extime)`（同时满足分区表唯一约束必须含分区键） |
| B5 | outbox 统一 13 列、`status smallint`（0=PENDING/1=SENT/2=FAILED）、`UNIQUE(event_id)`、部分索引 `WHERE status=0`；payload 原样保留 |
| B6 | enter/exit `terminal_no/terminal_trans_no` → `bigint`；`fee.rate_version` → `smallint` + `opt2_code_map('fee_rate_version')`；weight `vehicle_color/vehicle_type` 码表映射 |
| B7 | 新建 `ods_raw_event_archive`（14 列，big_id PK + event_id UNIQUE）；`dim_service_area` 补 `service_code`；`weight.location_id` → `integer` |

### 2.3 字典与码表

- 8 张 `dim_*` 由「维表 ∪ 事实表码/名称对 ∪ 兜底补码」生成，主键按 code 稳定排序：
  - `dim_toll` 912：`ods_szdn_toll`(321) + location_dict toll(336) + 事实站码/站名对 + **fee `entollstationhex` 补码**（该值与现网 `hex_code` 0/1,016 匹配）；
  - `dim_gantry` 1,551：`ods_szdn_gantry` + `gantry_ip` + location_dict gantry + addcode + fee `gantryid` 补码；
  - `dim_location` 2,298：`zdata_location_dict` 原 id 1,644 + gantry 补码 643 + 轨迹点未收录位置 10 + 称重 location 1；
  - `dim_service_area` 109（`ods_szdn_service` 按 code 去重 + location_dict service 合并）、`dim_obu` 382（fee obusn/obumac）。
- `opt2_code_map` 13 个域：`datasource/cameratype/car_brand/result_type/cover/env_state/vehicle_color/vehicle_type/data_type/fee_rate_version/outbox_table/outbox_op/outbox_status`。
  **`car_brand` 的 98 个中文品牌码是迁移期按名称排序动态分配的**，生产需与应用码表对齐后再固化。

### 2.4 单位与取值口径（需业务确认的显式假设）

| 字段 | 转换 | 说明 |
|---|---|---|
| fee 金额/里程/总重 | `round(x*100)::integer` | 分 / 0.01 / 0.01kg；最大 26,826,900 fits int4 |
| exit `fee/pay_fee/trans_fee/discount_fee/fee_mileage` | 原 int4 原样保留 | 36 号文档遗留问题：原单位是元还是分未确认，**不做二次放大** |
| exit `feerate` | `round(feerate*10000)::integer` | 0.0000–1.1300 → 0–11300 |
| enter `en_weight` | `round(enweight)`（kg） | `trans_fee=round(transfee*100)`（分，基准恒 0） |
| weight `load_rate` | `round(loadRate*10000)::smallint` | 最大 4,742 fits smallint |
| addcode `lon/lat` | `round(x*1e6)::integer` | 1e-6 度 |
| IPv4 `device_ip` | 有符号 int4 补码 | 172.16.x.x 等 ≥128.0.0.0 存为负数，`v & 0xFFFFFFFF` 可还原 |
| 车牌 | `split_part(x,'_',1)` + 后缀颜色码 | fee/enter/exit 均带 `_颜色` 后缀；trail 无后缀；weight 正则校验（`^[\u4e00-\u9fff][A-Z][A-Z0-9]{4,6}$`） |
| 车道号 | 取 `entolllaneid/extolllaneid` 末两位数字 | fee 的 `entolllaneid` 本身是 01..72；exit `-1` → NULL |
| terminal hex | `('x'||lpad(v,12,'0'))::bit(48)::bigint` | 12 位/8 位 hex 串无损转 bigint |

---

## 3. 执行结果

### 3.1 基准恢复

- 首轮直接恢复：4,440 条 ERROR（`int1` 类型不存在、`pg_systimestamp()` 不存在 → `zdata_location_dict` 1,646 行与 `kafka_message_record` 丢失）。
- 加 `scripts/00_pg18_compat_shim.sql`（`CREATE DOMAIN public.int1 AS smallint` + `pg_systimestamp()`）后重灌：**0 ERROR，56 表**；
  10 张目标表行数 936/356/851/1,016/317/270/300/3/682/2,159 = **6,890**，8 张字典源表 = **5,610**，与 36 号文档完全一致。

### 3.2 行数/列数/校验

| 表 | legacy 行/列 | opt2 行/列 | 备注 |
|---|---:|---:|---|
| ods_rt_szdn_snapshot_flow_addcode | 936 / 43 | 936 / 26 | 36 行 hex big_id + 全空字段，雪花 ID 映射记录 `legacy_bigid_hex32→snowflake` |
| ods_rt_szdn_snapshot_flow_provcapture_addcode | 356 / 82 | 356 / 38 | guid 356→354 distinct；gantry_id 仅 3 行解析，353 行登记未映射 |
| ods_rt_szdn_snapshot_flow_stationcapture_addcode | 851 / 34 | 851 / 22 | orgcode lpad 9 位匹配 dim_org 792/792 |
| ods_lwzxsfsj_fee_records_01 | 1,016 / 136 | 1,016 / 34 | entry_station_id 1016/1016（hex 补码）；rate_version 4 值码表 |
| ods_lwzxsfsj_fee_station_enter_01 | 317 / 35 | 317 / 20 | entry_station_id 317/317；terminal hex→bigint |
| ods_lwzxsfsj_fee_station_exit_01 | 270 / 67 | 270 / 32 | entry_station_id 69/270（`-1`×200、`0`×1 占位）；exit_station_id 270/270 |
| ods_szdn_province_border_vehicle_weight_newstructure | 300 / 32 | 300 / 24 | 轴重 300/300 二进制回环一致；脏车牌 200 行 plate=NULL |
| ods_cxzt_fwqclls | 3 / 18 | 3 / 16 | datauuid md5 确定性 UUID |
| zdata_trail_fitting | 682 / 20 | 682 / 19 | 60 个日分区；PK(big_id,extime)+UNIQUE(cid,extime) |
| search_sync_outbox | 2,159 / 13 | 2,159 / 13 | id 重分配雪花（max seq 2,155）；event_id 32hex→uuid |
| ods_raw_event_archive | 缺失 | 0 / 14 | 空表起步 |
| **合计** | **6,890 / 480** | **6,890 / 244**（+archive 14） | `opt2_id_map` 6,890 行 |

**校验（`validate_opt2.py`）：127 passed / 0 failed**，覆盖：
行数与列数（11 表）、雪花布局（worker=0/seq<4096/时间范围）、雪花解码时间与事件时间逐行一致（10 表，阈值 1s 内 0 违例）、
业务唯一性（datauuid×5 / (cid,extime) / event_id）、金额/重量/里程/坐标守恒（20 组 sum）、字典孤儿（17 组=0）、
id_map 完整性与 join 覆盖、码表覆盖、smallint 字典上限（最大 gantry_id 1,551）、fee 车牌拆分数一致、
轨迹 codec v2 逐点回环（11,139 点，0 坏）、称重轴重逐行回环（300 行，0 坏）。

**轨迹 codec v2 结果**：`stateType` 分布 FeeRecord 5,769 / GantryCapture 4,618 / StationCapture 739 /
ProvCapture 6 / BorderWeighing 5 / ServiceArea 2；3,984 点原始 JSON 无 lon/lat，其中 3,964 点由 `dim_location` 回填，
17 点无坐标以 `flags bit1=coord_missing` 标记（lon/lat 写 0）；`point_count` 合计 11,139。
`stateType` 6 类用 2 位 state + flags bit0 扩展无损编码（0..5），flags bit1 表示坐标缺失。

### 3.3 体积与查询冒烟

- 10 张表 total：legacy 8,142,848 B → opt2 4,841,472 B + 轨迹分区 5,496,832 B = 10,338,304 B。
  其中 outbox 3,096 kB（payload 未压缩）与轨迹 60 分区索引开销（5.37 MB）是主因；
  其余 9 表明显下降（如 fee 1,224→344 kB、addcode 640→360 kB、prov 296→160 kB）。
- 切名后 `EXPLAIN (ANALYZE, BUFFERS)`：addcode/fee `(plate, time)` 倒序查询走 `Index Scan Backward`；
  outbox `WHERE status=0 ORDER BY id` 走部分索引 `ix_opt2_sync_outbox_pending`；trail 走分区 `Merge Append`。
- 切名 → 回滚 → 再切名演练通过：切名后 base 表列数 26/38/22/34/20/32/24/16/19/13/14、trail `relkind='p'`；
  回滚后恢复 legacy 列数 43/82/34/136/35/67/32/18/20/13；最终态为 opt2 live，10 张 `*_legacy` 保留。
- **全量字段注释**（`006_column_comments.sql`）：11 张 opt2 表 + 8 张 `dim_*` + 6 张 `opt2_*` 元数据表共 25 张表 / 334 列
  全部补齐表注释与列注释（`col_description` 缺失 0），`zdata_trail_fitting` 的 19 列注释已同步到全部分区；
  校验见 `docs/flink/evidence/20261224-opt2-migration/column_comments_verify.txt`。

---

## 4. 踩坑记录（如实）

| # | 现象 | 根因 | 处置 | 证据 |
|---|---|---|---|---|
| 1 | 直接恢复 dump 报 4,440 条 ERROR，`zdata_location_dict`/`kafka_message_record` 建表失败并丢全部 INSERT | openGauss 3.0 专有类型 `int1` 与函数 `pg_systimestamp()` 在 PG18 不存在 | 先建 `DOMAIN int1 AS smallint` 与 `pg_systimestamp()`（`00_pg18_compat_shim.sql`）；注意 PG 不支持 `CREATE DOMAIN IF NOT EXISTS` | `01_restore.log`、`scripts/00_pg18_compat_shim.sql` |
| 2 | 字典种子报 `integer out of range` | IPv4 转 int4 时 172.16.x.x 等无符号值 ≥2^31，溢出有符号 int4 | `opt2_ip2int` 按 32 位补码存有符号 int4（172.x 为负），`& 0xFFFFFFFF` 可还原 | `02_ddl.log` 首跑失败、`001_shadow_ddl.sql` |
| 3 | `jsonb_array_elements_text(text[]) does not exist` | `trailpoints` 是 `text[]` 数组不是 jsonb | 先 `to_jsonb(trailpoints)` 再展开 | `03_dict.log` |
| 4 | `prov` 建唯一索引失败：`uq_opt2_flow_prov_guid` 重复 | 基准 `prov.guid` 356 行只有 354 个 distinct（截取 `_` 后 32hex 仍重复 2 个） | 不建 `UNIQUE(guid)`，仅保留 `UNIQUE(datauuid)`；重复属源数据质量问题 | `04_migrate.log`、`validation_report.json` |
| 5 | 雪花分配报 `column "check_time" does not exist` | weight 表列名是 camelCase（`"checkTime"` 等），未加双引号被折叠为小写 | 所有 camelCase 列在 SQL/Python 中加双引号 | `migrate_opt2.py` ALLOC_SPECS |
| 6 | psycopg 找不到 `opt2_id_alloc` | 连接默认 search_path 为 `public`，对象在 `jl_data01` | 连接串加 `options='-c search_path=jl_data01'`；psql 脚本内 `SET search_path` | `migrate_opt2.py` |
| 7 | 校验 SQL 报列歧义 / `aggregate function calls cannot contain set-returning function` | join legacy 与 opt2 同名列未加别名；`opt2_snowflake_decode` 是 SRF 不能直接包在 `min()` 里 | 时间列统一加 `l.`；SRF 改 `LATERAL opt2_snowflake_decode(...)` | `validate_opt2.py`、`final_state.sql` |
| 8 | 切名演练首次挂起 2 分钟超时 | Python 侧 `SELECT` 开了事务并持 `AccessShareLock`，同库另一连接 `ALTER TABLE RENAME` 等 `AccessExclusiveLock` | `snapshot()` 结束即 `conn.commit()` 释放锁；演练脚本保持 psql 独立连接 | `cutover_smoke.py`（首次超时后被 kill，状态未污染） |
| 9 | 切名后 legacy 表只剩 8 张匹配 `_legacy_20261224` | PG 标识符上限 63 字节，2 个长表名（stationcapture 65、weight 68）被截断 | 统一改短后缀 `_legacy`（最长 58 字节），重跑切名/回滚演练 10/10 通过 | `final_state.txt` §10 |
| 10 | 轨迹点 3,984/11,139 无 lon/lat | GantryCapture/StationCapture/ProvCapture 等 JSON 点只有 `locationId/locationCode`，没有经纬度 | 用 `dim_location` 回填 3,964 点；17 点无坐标写 0 并在 codec flags bit1 标记 `coord_missing` | `validation_report.json` trail 段 |
| 11 | 轨迹点 15 个 `locationId` 未收录字典（gantry 码 / 中文省界名 / devip） | `zdata_location_dict` 覆盖 11,114/11,129；称重 location 为中文文本 | `002_dict_seed.sql` §8.2/8.3/8.4 兜底补码（+643 gantry、+10 轨迹、+1 称重）；迁移后未匹配点=0 | `03_dict.log`、`04_migrate.log` |
| 12 | fee `entollstationhex` 与 `ods_szdn_toll.hex_code` 0/1,016 匹配；exit/enter/trail 14 位站码 exact 覆盖率低 | 字典码制与事实码不一致 | `dim_toll` 合并 location_dict + 事实站码/名称对 + fee hex 码补码（912 行）；exit `-1`/`0` 占位登记 `opt2_unmapped` 并置 NULL | `probe_values.out.txt`、`final_state.txt` §7 |
| 13 | weight 车牌 200/300 为脏值（`车牌`189、`车牌图片未匹配`11）；prov `gantryid` 353/356 为 `G0001/G0002` 占位 | 源数据质量问题 | 非法车牌置 NULL 保留行与轴重；占位 gantryid 不猜码，`gantry_id` NULL 并登记 `opt2_unmapped` | `final_state.txt` §7 |
| 14 | 小数据量下 opt2 总体积反而大于 legacy（10.34 MB vs 8.14 MB） | 轨迹 60 个日分区 × 5 索引 = 5.37 MB 固定开销；outbox payload 未压缩 3.1 MB | 如实记录：本轮验证结构与正确性，体积/写入收益需按 25M/生产量级复测；生产可评估月分区或减少分区索引 | `summary_compare.txt`、`final_state.txt` §1/§3 |

> 其他口径记录：legacy `big_id` 数字行也全部重新分配雪花 ID（不是保留原值），保证主键语义统一且时间有序；
> 原值在 `opt2_id_map.old_key` 可追溯。若生产要求保留存量数字 big_id，可改为只对非数字/空值分配雪花并调整映射（不影响 DDL）。

---

## 5. 复现步骤（从零到切名，WSL）

```bash
cd /mnt/d/work/IdeaProjects/car-monit-api
export PGPASSWORD=pg-test-2026 PGCLIENTENCODING=UTF8

# 1) 清空并重建 jl_data01（用户已授权删除旧 benchmark 残留）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -c 'DROP SCHEMA IF EXISTS jl_data01 CASCADE'
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -c 'CREATE SCHEMA jl_data01'

# 2) 加载 PG18 兼容 shim + 基准 dump
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -f docs/flink/evidence/20261224-opt2-migration/scripts/00_pg18_compat_shim.sql
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -f docs/jl_data01-26-11-30.sql > /tmp/restore.log 2>&1

# 3) 迁移（001 DDL + 002 字典 + 雪花分配 + 003 SQL 变换 + weight/trail Python 变换）
cd pro-business-api/src/main/resources/sql/opt2
python3 migrate_opt2.py

# 4) 校验（127 项，写 opt2_validation_results）
python3 validate_opt2.py > /tmp/validation_report.json

# 5) 切名 / 回滚 / 再切名演练（最终 opt2 live，并自动执行 006 字段注释）
python3 cutover_smoke.py > /tmp/cutover_smoke_report.json
```

单步脚本：`001_shadow_ddl.sql`（可重复执行重建影子表）、`002_dict_seed.sql`、`003_transform_ods.sql`、
`004_cutover.sql`、`005_rollback.sql`、`006_column_comments.sql`；证据归档与脚本清单见
`docs/flink/evidence/20261224-opt2-migration/README.md`。

---

## 6. 当前数据库状态（交接时核对）

- `traffic.jl_data01`：11 张 opt2 表为**当前生效表**（`zdata_trail_fitting` 为分区表，60 个分区）；
  10 张 legacy 表以 `*_legacy` 保留；8 张 `dim_*`；`opt2_id_map`(6,890) / `opt2_id_alloc`(6,890) /
  `opt2_code_map` / `opt2_unmapped`(6 类) / `opt2_migration_progress`(10 行 OK) / `opt2_validation_results`(127 行 passed)。
- 函数：`opt2_snowflake_encode/decode`、`opt2_ip2int`、`opt2_hex2bigint`（schema `jl_data01`）。
- `traffic` 库的 `carmonit` schema 未改动；`jl_data01` 其余 legacy 字典源表（`ods_szdn_*`、`zdata_location_dict` 等）保留原样。
- `cmt-pg18` 参数保持 4GB/1GB；未重启其他容器。

---

## 7. 遗留与下一步

1. **读写代码兼容（36 号 §6，未做）**：9 个 Mapper XML / 28 条语句、`TrailFittingJdbcSink`、`TrailPointCodec`（Java 侧需实现 v2 并与 Python 逐字节对齐）、
   `SearchTables`/`DictionaryLoader`/`OutboxRelay` 仍需按 opt2 列与字典改写；当前切名后旧代码直连会报列不存在。
2. **生产在线迁移**：本轮是测试库离线切名；生产须按 18 号 §5 / 36 号 §8 走「加列→双写→分批回填→切约束→观察→下线旧列」，
   新索引 `CREATE INDEX CONCURRENTLY`；`opt2_code_map`（尤其 `car_brand` 98 个动态码、`fee_rate_version`）需与应用码表对齐固化。
3. **单位确认**：exit 的 `fee/pay_fee/trans_fee/discount_fee/fee_mileage` 原 int4 是元还是分未确认（本轮原样保留）；
   fee `total_weight` 按 ×100 存 0.01kg 单位需业务确认。
4. **字典缺口**：prov `gantryid` `G0001/G0002`（353 行）需业务给出真实门架码或接受 NULL；weight 200 行脏车牌需上游治理。
5. **轨迹分区粒度**：小数据量下 60 个日分区 × 5 索引开销显著，生产可按保留期/查询回放评估日分区 vs 月分区，并考虑减少分区上的二级索引。
6. **outbox payload v4**：本轮保持原 JSON（ES 契约不变）；v4 短字段改名需与 ES 模板/relay 一起评估。
7. **校验脚本局限**：`validate_opt2.py` 面向 `jl_data01` 下 legacy 原名 + `*_opt2` 影子表运行（切名前）；切名后复跑需先 `005_rollback.sql` 或改表名。
8. **字段缺失核对**：opt2 与原表的逐列归属（480 列：保留 217 / dim 外置 32 / 拆分 3 / 去除 228）及 14 个疑似遗漏字段见
   [38-opt2字段缺失核对与去除理由.md](38-opt2字段缺失核对与去除理由.md)。
