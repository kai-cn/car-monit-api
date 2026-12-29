-- ============================================================================
-- @description 将 legacy 种子合并结果（C 独有门架/收费站）增量同步到新模型 dim_* 维表。
--              为什么不是直接重跑 002_dict_seed.sql：
--              1) 002 是按 code 排序 row_number() 重新发号并整表 INSERT，已在切名后的
--                 事实表（gantry_id/toll_id 等 smallint 代理键）上引用现网维表 ID，
--                 整表重建会导致既有 ID 偏移、事实表外键全部错位；
--              2) 切名后事实表已丢弃原始 code 列（仅保留代理键），无法再按旧表重算。
--              因此本脚本采用「保留既有 ID + 按 002 优先级（ods_szdn_* 为 prio 1）
--              刷新既有行属性 + 缺失码以 max(id)+1 追加」的幂等口径：
--              - dim_toll: 刷新既有行（仅命中来源变更的 S0081360050030）+ 追加 5 条；
--              - dim_gantry: 刷新既有行（location_dict 来源的 20 条补 hex/pile_no）
--                            + 追加 12 条（虚拟/站前门架，仅 legacy 有）；
--              - dim_location: 按 002 §8.2 补齐 dim_gantry 中未收录的门架码（12 条）；
--                收费站不补 dim_location（002 口径仅从 zdata_location_dict 收 toll，
--                基线中另有 11 个 legacy 收费站也不在 dim_location）。
--              可重复执行（幂等）：二次执行 UPDATE 0 / INSERT 0。
-- @author Tencent Hunyuan Hy
-- @date 2026-12-29 18:52:00
-- @usage psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
--              -f deploy/sql/legacy/opt2/008_seed_merge_newmodel_sync.sql
-- @dependencies 000_legacy_seed_merge_c.sql（先写入 legacy ods_szdn_gantry/ods_szdn_toll）、
--               001_shadow_ddl.sql 创建的 dim_road/dim_section/dim_org/dim_toll/dim_gantry/dim_location
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 1. dim_toll：按 prio 1（ods_szdn_toll）刷新既有行，ID 不变 ----------
UPDATE dim_toll d
SET toll_name = COALESCE(NULLIF(btrim(t.toll_name), ''), d.toll_name),
    org_id    = COALESCE(o.org_id, d.org_id),
    hex_code  = COALESCE(NULLIF(btrim(t.hex_code), ''), d.hex_code),
    source    = 'ods_szdn_toll'
FROM ods_szdn_toll t
LEFT JOIN dim_org o ON o.org_code = t.org_code
WHERE d.toll_code = t.toll_code
  AND ROW(d.toll_name, d.org_id, d.hex_code, d.source)
      IS DISTINCT FROM ROW(
        COALESCE(NULLIF(btrim(t.toll_name), ''), d.toll_name),
        COALESCE(o.org_id, d.org_id),
        COALESCE(NULLIF(btrim(t.hex_code), ''), d.hex_code),
        'ods_szdn_toll'
      );

-- ---------- 2. dim_toll：追加 legacy 中尚未收录的收费站（新 ID = max + 顺序号） ----------
WITH missing AS (
  SELECT t.toll_code,
         NULLIF(btrim(t.toll_name), '') AS toll_name,
         o.org_id,
         NULLIF(btrim(t.hex_code), '') AS hex_code
  FROM ods_szdn_toll t
  LEFT JOIN dim_org o ON o.org_code = t.org_code
  LEFT JOIN dim_toll d ON d.toll_code = t.toll_code
  WHERE d.toll_id IS NULL
    AND t.toll_code IS NOT NULL AND btrim(t.toll_code) <> ''
    AND t.toll_code NOT IN ('-1', '0')
), numbered AS (
  SELECT m.*,
         (SELECT coalesce(max(toll_id), 0) FROM dim_toll)
           + row_number() OVER (ORDER BY m.toll_code) AS new_id
  FROM missing m
)
INSERT INTO dim_toll (toll_id, toll_code, toll_name, org_id, hex_code, source)
SELECT new_id::smallint, toll_code, toll_name, org_id, hex_code, 'ods_szdn_toll'
FROM numbered;

-- ---------- 3. dim_gantry：按 prio 1（ods_szdn_gantry）刷新既有行，ID 与 device_ip 不变 ----------
-- NOTE: device_ip 在 legacy 门架表中无此列，保留既有取值（可能来自 location_dict/addcode），不覆盖。
UPDATE dim_gantry d
SET gantry_name = COALESCE(NULLIF(btrim(g.gantry_name), ''), d.gantry_name),
    road_id     = COALESCE(r.road_id, d.road_id),
    section_id  = COALESCE(s.section_id, d.section_id),
    toll_id     = COALESCE(t.toll_id, d.toll_id),
    org_id      = COALESCE(o.org_id, d.org_id),
    hex_code    = COALESCE(NULLIF(btrim(g.hex_code), ''), d.hex_code),
    pile_no     = COALESCE(NULLIF(btrim(g.pile_no), ''), d.pile_no),
    lon         = COALESCE(CASE WHEN g.lon ~ '^-?[0-9]+(\.[0-9]+)?$'
                                THEN round(g.lon::numeric * 1000000)::int END, d.lon),
    lat         = COALESCE(CASE WHEN g.lat ~ '^-?[0-9]+(\.[0-9]+)?$'
                                THEN round(g.lat::numeric * 1000000)::int END, d.lat)
FROM ods_szdn_gantry g
LEFT JOIN dim_road r ON r.road_code = g.road_code
LEFT JOIN dim_section s ON s.section_code = g.section_code
LEFT JOIN dim_toll t ON t.toll_code = g.toll_code
LEFT JOIN dim_org o ON o.org_code = g.org_code
WHERE d.gantry_code = g.gantry_code
  AND ROW(d.gantry_name, d.road_id, d.section_id, d.toll_id, d.org_id,
          d.hex_code, d.pile_no, d.lon, d.lat)
      IS DISTINCT FROM ROW(
        COALESCE(NULLIF(btrim(g.gantry_name), ''), d.gantry_name),
        COALESCE(r.road_id, d.road_id),
        COALESCE(s.section_id, d.section_id),
        COALESCE(t.toll_id, d.toll_id),
        COALESCE(o.org_id, d.org_id),
        COALESCE(NULLIF(btrim(g.hex_code), ''), d.hex_code),
        COALESCE(NULLIF(btrim(g.pile_no), ''), d.pile_no),
        COALESCE(CASE WHEN g.lon ~ '^-?[0-9]+(\.[0-9]+)?$'
                      THEN round(g.lon::numeric * 1000000)::int END, d.lon),
        COALESCE(CASE WHEN g.lat ~ '^-?[0-9]+(\.[0-9]+)?$'
                      THEN round(g.lat::numeric * 1000000)::int END, d.lat)
      );

-- ---------- 4. dim_gantry：追加 legacy 中尚未收录的门架（必须先于步骤 5 的 dim_location 补码） ----------
WITH missing AS (
  SELECT g.gantry_code,
         NULLIF(btrim(g.gantry_name), '') AS gantry_name,
         r.road_id,
         s.section_id,
         t.toll_id,
         o.org_id,
         NULLIF(btrim(g.hex_code), '') AS hex_code,
         NULLIF(btrim(g.pile_no), '') AS pile_no,
         CASE WHEN g.lon ~ '^-?[0-9]+(\.[0-9]+)?$' THEN round(g.lon::numeric * 1000000)::int END AS lon_i,
         CASE WHEN g.lat ~ '^-?[0-9]+(\.[0-9]+)?$' THEN round(g.lat::numeric * 1000000)::int END AS lat_i
  FROM ods_szdn_gantry g
  LEFT JOIN dim_road r ON r.road_code = g.road_code
  LEFT JOIN dim_section s ON s.section_code = g.section_code
  LEFT JOIN dim_toll t ON t.toll_code = g.toll_code
  LEFT JOIN dim_org o ON o.org_code = g.org_code
  LEFT JOIN dim_gantry d ON d.gantry_code = g.gantry_code
  WHERE d.gantry_id IS NULL
    AND g.gantry_code IS NOT NULL AND btrim(g.gantry_code) <> ''
), numbered AS (
  SELECT m.*,
         (SELECT coalesce(max(gantry_id), 0) FROM dim_gantry)
           + row_number() OVER (ORDER BY m.gantry_code) AS new_id
  FROM missing m
)
INSERT INTO dim_gantry (gantry_id, gantry_code, gantry_name, road_id, section_id, toll_id, org_id,
                        hex_code, pile_no, lon, lat, device_ip)
SELECT new_id::smallint, gantry_code, gantry_name, road_id, section_id, toll_id, org_id,
       hex_code, pile_no, lon_i, lat_i, NULL
FROM numbered;

-- ---------- 5. dim_location：按 002 §8.2 口径补齐 dim_gantry 中未收录的门架码 ----------
INSERT INTO dim_location (location_id, location_type, location_code, name, road_id, section_id,
                          toll_id, org_id, pile_no, lon, lat, device_ip)
SELECT (SELECT coalesce(max(location_id), 0) FROM dim_location)
         + row_number() OVER (ORDER BY g.gantry_code),
       1, g.gantry_code, g.gantry_name, g.road_id, g.section_id,
       g.toll_id, g.org_id, g.pile_no, g.lon, g.lat, g.device_ip
FROM dim_gantry g
WHERE NOT EXISTS (
  SELECT 1 FROM dim_location l WHERE l.location_code = g.gantry_code
);
