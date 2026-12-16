## bench（带索引 COPY）

| rows | case | variant | index | 秒 | 行/s | heap MiB | idx MiB | total MiB | B/行 | WAL MiB |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| 25000000 | columnar | columnar-high | pk | 275.19 | 90,847 | 930.7 | 537.0 | 1467.7 | 61.6 | 3093.0 |
| 25000000 | columnar | columnar-low | pk | 199.39 | 125,381 | 1574.7 | 537.0 | 2111.7 | 88.6 | 3738.9 |
| 25000000 | pk | seq-text | pk | 202.89 | 123,219 | 5744.5 | 1185.8 | 6931.7 | 290.7 | 8011.7 |
| 25000000 | pk | snowflake | pk | 157.06 | 159,179 | 5139.8 | 537.0 | 5678.1 | 238.2 | 6772.7 |
| 25000000 | pk | uuid-text | pk | 988.85 | 25,282 | 5918.6 | 1837.6 | 7757.7 | 325.4 | 9196.8 |
| 25000000 | schema | compact | 4 | 714.34 | 34,997 | 3004.8 | 4202.1 | 7207.7 | 302.3 | 13151.1 |
| 100000000 | schema | compact | pk | 452.07 | 221,207 | 12019.2 | 2148.0 | 14170.2 | 148.6 | 18122.3 |
| 25000000 | schema | legacy | 4 | 1302.05 | 19,201 | 5139.8 | 5204.1 | 10345.2 | 433.9 | 16517.9 |
| 100000000 | schema | legacy | pk | 673.71 | 148,432 | 20559.2 | 2148.0 | 22712.2 | 238.2 | 27148.9 |

## index（构建）

| case | variant | mode | 个数 | 构建秒 | 索引 MiB |
|---|---|---|---:|---:|---:|
| columnar | columnar-high | pk | 1 | 0.00 | 537.0 |
| columnar | columnar-low | pk | 1 | 0.00 | 537.0 |
| pk | seq-text | pk | 1 | 226.56 | 1185.8 |
| pk | snowflake | pk | 1 | 131.09 | 537.0 |
| pk | uuid-text | pk | 1 | 208.01 | 1408.0 |
| schema | compact | 4 | 4 | 220.65 | 2795.1 |
| schema | compact | pk | 1 | 515.30 | 2148.0 |
| schema | legacy | 4 | 4 | 403.19 | 3450.2 |
| schema | legacy | pk | 1 | 848.73 | 2148.0 |

## queries

| case | variant | mode | query | pass | 秒 |
|---|---|---|---|---:|---:|
| columnar | columnar-high | pk | point | 1 | 0.0057 |
| columnar | columnar-high | pk | point | 2 | 0.0020 |
| columnar | columnar-low | pk | point | 1 | 0.0033 |
| columnar | columnar-low | pk | point | 2 | 0.0017 |
| pk | seq-text | pk | point | 1 | 0.0058 |
| pk | seq-text | pk | point | 2 | 0.0005 |
| pk | snowflake | pk | point | 1 | 0.0038 |
| pk | snowflake | pk | point | 2 | 0.0007 |
| pk | uuid-text | pk | point | 1 | 0.0036 |
| pk | uuid-text | pk | point | 2 | 0.0005 |
| schema | compact | 4 | agg_1d | 1 | 1.4662 |
| schema | compact | 4 | agg_1d | 2 | 0.2694 |
| schema | compact | 4 | count_distinct | 1 | 19.5081 |
| schema | compact | 4 | count_distinct | 2 | 7.0460 |
| schema | compact | 4 | point | 1 | 0.0060 |
| schema | compact | 4 | point | 2 | 0.0008 |
| schema | compact | pk | point | 1 | 0.0064 |
| schema | compact | pk | point | 2 | 0.0008 |
| schema | legacy | 4 | agg_1d | 1 | 13.8115 |
| schema | legacy | 4 | agg_1d | 2 | 0.4613 |
| schema | legacy | 4 | count_distinct | 1 | 68.5430 |
| schema | legacy | 4 | count_distinct | 2 | 52.1802 |
| schema | legacy | 4 | point | 1 | 0.0063 |
| schema | legacy | 4 | point | 2 | 0.0009 |
| schema | legacy | pk | point | 1 | 0.0162 |
| schema | legacy | pk | point | 2 | 0.0007 |

## 逐索引体积（写入后）

| 文件 | index | bytes MiB | unique |
|---|---|---:|---|
| benchidx-columnar-columnar-high-pk-25000000.csv | pk_og_col_high | 537.0 | true |
| benchidx-columnar-columnar-low-pk-25000000.csv | pk_og_col_low | 537.0 | true |
| benchidx-pk-seq-text-pk-25000000.csv | og_pk_seq_text_fact_capture_pkey | 1185.8 | true |
| benchidx-pk-snowflake-pk-25000000.csv | og_pk_snowflake_fact_capture_pkey | 537.0 | true |
| benchidx-pk-uuid-text-pk-25000000.csv | og_pk_uuid_text_fact_capture_pkey | 1408.0 | true |
| benchidx-schema-compact-4-25000000.csv | idx_og_schema_compact_plate_date | 968.3 | false |
| benchidx-schema-compact-4-25000000.csv | idx_og_schema_compact_facility_time | 752.1 | false |
| benchidx-schema-compact-4-25000000.csv | idx_og_schema_compact_date_facility | 537.8 | false |
| benchidx-schema-compact-4-25000000.csv | idx_og_schema_compact_event_id | 537.0 | true |
| benchidx-schema-compact-pk-100000000.csv | og_schema_compact_fact_capture_pkey | 2148.0 | true |
| benchidx-schema-legacy-4-25000000.csv | idx_og_schema_legacy_plate_date | 1408.0 | false |
| benchidx-schema-legacy-4-25000000.csv | idx_og_schema_legacy_date_facility | 753.1 | false |
| benchidx-schema-legacy-4-25000000.csv | idx_og_schema_legacy_facility_time | 752.1 | false |
| benchidx-schema-legacy-4-25000000.csv | idx_og_schema_legacy_event_id | 537.0 | true |
| benchidx-schema-legacy-pk-100000000.csv | og_schema_legacy_fact_capture_pkey | 2148.0 | true |
