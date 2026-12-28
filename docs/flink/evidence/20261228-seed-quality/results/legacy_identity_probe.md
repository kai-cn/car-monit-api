# legacy 标识设计实测（文档解读证据）

```sql
-- 版本 uuid 与点数
SELECT point_count, type, enter_time, exit_time, create_time FROM jl_data01.zdata_trail_tracks
WHERE uuid='d5a0ca3f-b24a-4366-a19a-a3cc6de43858' ORDER BY point_count LIMIT 5;
```

## 第一版 zdata_trail_tracks
- 行数 1379 / distinct uuid 606，多版本 uuid 265 个，单 uuid 最多 25 个版本。
- uuid 格式 {'uuid36': 1379}，type 分布 [['0', '879'], ['1', '500']]。
- trail_points 点数 8287，distinct pointUuid 3015；点字段 ['captureTime', 'directionIn', 'locationCode', 'pointUuid', 'stateType']。

| stateType | 点数 | distinct pointUuid | 格式 |
|---|---:|---:|---|
| BorderWeighingCapture | 3 | 3 | {'uuid36': 3} |
| FeeRecord | 642 | 297 | {'32hex': 642} |
| FeeStationEnter | 387 | 149 | {'32hex': 387} |
| FeeStationExit | 153 | 86 | {'32hex': 153} |
| GantryCapture | 3437 | 945 | {'uuid36': 3432, 'NULL': 5} |
| ProvCapture | 423 | 171 | {'uuid36': 423} |
| ServiceAreaCapture | 54 | 0 | {'NULL': 54} |
| StationCapture | 3188 | 1364 | {'uuid36': 3158, 'NULL': 30} |

## 第二版 zdata_trail_fitting_legacy
- 行数 682 / distinct cid 682，cid 格式 {'32hex': 641, 'uuid36': 41}，trailtype [['0', '373'], ['1', '309']]。
- trailpoints 点数 11139，distinct pointUuid 11130；点字段 ['captureTime', 'lat', 'locationCode', 'locationId', 'lon', 'orgCode', 'pileNo', 'platenumber', 'pointUuid', 'sectionCode', 'stateType']。

| stateType | 点数 | distinct pointUuid | 格式 |
|---|---:|---:|---|
| ZdTrails:BorderWeighing | 5 | 5 | {'uuid36': 5} |
| ZdTrails:FeeRecord | 5769 | 5765 | {'32hex': 5769} |
| ZdTrails:GantryCapture | 4618 | 4614 | {'uuid36': 4618} |
| ZdTrails:ProvCapture | 6 | 6 | {'uuid36': 6} |
| ZdTrails:ServiceArea | 2 | 2 | {'uuid36': 2} |
| ZdTrails:StationCapture | 739 | 738 | {'uuid36': 739} |

## 流水表标识列
| 表.列 | 总行数 | 非空 | distinct | 格式 | 样例 |
|---|---:|---:|---:|---|---|
| fee_records_01.cid | 1016 | 816 | 816 | {'32hex': 816} | 7cd6811160cd4886bb5e85c678d75509, 1bcb5d62c5da425581afdae98b31e205, b29c91ae837c457db627596144a34f41 |
| fee_station_enter_01.cid | 317 | 117 | 117 | {'32hex': 117} | 08b6066ccfd34b088a32a01baab39a5e, 93496e7ad14f4ff5a20569b8a5c5e641, 3a7a8c3c275044cb85a906bd6b877849 |
| fee_station_exit_01.cid | 270 | 70 | 70 | {'32hex': 70} | 931943d4f03e42c9a1ccaafda47b7e02, ac4b22f7bde6404c8613b52926832e87, 24b34badeb6a46bfaf6e6964faa522d2 |
| gantry.datauuid | 936 | 900 | 900 | {'uuid36': 900} | 699d8ba9-c265-4e4c-be87-cdac25dcc91a, 2032ee2a-e09a-40f5-80d2-fbcbccb2c85f, 7d34d00a-2536-4509-be09-e438484ffcfb |
| prov.datauuid | 356 | 356 | 356 | {'uuid36': 356} | 6cf53643-0190-4d06-8db3-6e8d60e23742, 8a0ba0dc-0ea8-4ca3-9742-3b390561df57, 16c880b7-4e0f-4bd2-a376-6f9b4b91e4dd |
| prov.guid | 356 | 356 | 356 | {'other': 356} | 20250909094657_AC42268DB7F985D85D7BC4F75C5CBAA6, 20250909094701_A48EB1C1316D9BCA47386549BDBF1CAB, 20250909101007_0824A1096A2C2CDE4D51A5ABD3757DB7 |
| station.datauuid | 851 | 851 | 851 | {'uuid36': 851} | 5bd84494-bb87-402d-b020-536de1adbef8, 8584209c-8cc7-41cd-bc0f-74ec99cfaebc, 5db1e5a7-e747-42d8-9a53-3b7baac424fd |
| weight.datauuid | 300 | 300 | 300 | {'uuid36': 300} | 18f8e2af-6ebe-4b33-8f37-a688f441de37, 7379e7aa-e325-449b-9728-b8f6940c77f1, 67fb6580-6b8a-4649-abd7-632dc71c4799 |
| service_area.datauuid | 3 | 3 | 3 | {'other': 3} | uuid-fwq-20251023001, uuid-fwq-20251023002, uuid-fwq-20251023003 |

## pointUuid 命中对应流水表键（按 stateType）
| 版本 | 流水表键 | 点数 | pointUuid 非空 | 命中 | 命中率(非空口径) |
|---|---|---:|---:|---:|---:|
| v1 | station.datauuid | 3188 | 3158 | 1184 | 37.5% |
| v1 | gantry.datauuid | 3437 | 3432 | 700 | 20.4% |
| v1 | prov.datauuid | 423 | 423 | 143 | 33.8% |
| v1 | weight.datauuid | 3 | 3 | 3 | 100.0% |
| v1 | fee_records_01.cid | 642 | 642 | 498 | 77.6% |
| v1 | fee_station_exit_01.cid | 153 | 153 | 124 | 81.0% |
| v1 | fee_station_enter_01.cid | 387 | 387 | 298 | 77.0% |
| v1 | service_area.datauuid | 54 | 0 | 0 | - |
| v2 | fee_records_01.cid | 5769 | 5769 | 318 | 5.5% |
| v2 | gantry.datauuid | 4618 | 4618 | 234 | 5.1% |
| v2 | station.datauuid | 739 | 739 | 90 | 12.2% |
| v2 | prov.datauuid | 6 | 6 | 0 | 0.0% |
| v2 | weight.datauuid | 5 | 5 | 0 | 0.0% |
| v2 | service_area.datauuid | 2 | 2 | 0 | 0.0% |
