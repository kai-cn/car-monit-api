# opt2 最终 DDL 与配套说明（第十四轮）

> 对应报告：`docs/flink/33-流水表与轨迹表全链路优化v2-25M实测.md`
> 基准脚本：`car-monit-lakehouse/scripts/pg18-flow-opt.py --mode opt2`

## 文件

| 文件 | 内容 |
|---|---|
| `01-flow-tables.sql` | 8 张 ODS 流水表（门架/省界/收费站抓拍、收费/入口/出口流水、省界称重、服务区）最终表定义 |
| `02-trail-tables.sql` | `zdata_trail_fitting`（分区表）、`search_sync_outbox`、`ods_raw_event_archive` 最终表定义 |
| `03-indexes.sql` | 11 张表的 opt2 索引定义（时间/车牌索引一律 ASC；outbox 仅 PENDING 部分索引；weight/cxzt 补时间+车牌索引；trail 三棵索引去 INCLUDE/tiebreaker） |
| `04-dict-tables.sql` | `dim_gantry/road/section/toll/org/service_area/obu/location` 字典表（事实表去名称列后的还原落点） |

## 关键编码

### 轨迹点 `trailpoints_bin`（codec v2，版本字节 0x02）

```
byte 0       版本号 0x02
byte 1       点数 N (uint8)
每点：
  dt_ms      zigzag varint：首点相对 Unix epoch 毫秒，后续相对前一点毫秒差
  point_uuid 16 字节原始 UUID
  loc_id     uvarint 字典码（dim_location.location_id）
  lon_i      zigzag varint：首点绝对 1e-6 度，后续相对前一点差值
  lat_i      zigzag varint：同上
  speed      1 字节（0..254；255 = null/-1）
  flags      1 字节：bit0-1 state，bit2-3 direction，bit4-5 flags
```

6 点样本：v1 `2+6×41=248 B` → v2 `155 B`（约 25.8 B/点，-37%）；生产 21.9 点/行约 0.57 KB/行（v1 0.90 KB/行），仍可整行内联、不触发 TOAST。

### 称重轴重 `axle_weights_bin`

```
byte 0      轴数 n (uint8)
之后 n×2B   大端 uint16，单位 kg（与源 axleArray 一致；>65535 需走扩展/拒绝）
```

### 归档 `payload_z` / `payload_codec`

`payload_codec=1` 表示 `payload_z` 为 `zlib.compress(原始事件 JSON UTF-8, level=6)`；回放/审计先 inflate 再解析。`plate_key` 已删除，按 `plate_raw` 建 `(plate_raw, capture_time)` 索引（原表已存 `plate_raw`，`plate_key` 冗余）。

### Outbox `payload`（v4 紧凑 ES 文档）

`search_sync_outbox.payload` 保持 `text`，内容改为 v4 紧凑 JSON（示例，具体字段映射见报告 §5）：

```json
{"et":1793491200000,"pt":"赣A12345","loc":123,"lon":113.0001,"lat":23.0001,
 "spd":65,"lane":3,"dir":1,"q":1,"cid":"...","pc":6,"tt":1}
```

## 迁移顺序（摘要）

1. 先建 `04-dict-tables.sql` 并回填字典（事实表代理键依赖）。
2. 事实表按「加列 → Flink 双写 → 回填 → 切读 → 停写旧列 → 删旧列/滚动重建」执行，禁止对 2 亿行大表原地 `ALTER TYPE`。
3. 轨迹表 `trailpoints_bin` 先双写 v1/v2（版本字节区分），API 读路径切 codec v2 后保留旧列一个周期。
4. 新索引 `CREATE INDEX CONCURRENTLY`；旧索引先 `ALTER INDEX ... SET (enabled=false)` 观察再删。
5. Outbox/ES 按报告 §5 的 v4 映射与别名切换方案灰度；`search_sync_outbox_v2` 同步采用 PK(id)+PENDING 部分索引+v4 payload。
