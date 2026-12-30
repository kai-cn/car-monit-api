-- ============================================================================
-- @description 去 dim 表、流水直连 ODS 主数据：
--   1) OBU 外置撤回：fee_records / fee_station_exit 增加 obu_sn/obu_mac，回填后丢弃 dim_obu；
--   2) dim_location 中不在 zdata_location_dict 的补码行迁入 zdata_location_dict（保持 id 不变），
--      使位置字典以 ODS 主数据为唯一来源；
--   3) 流水外键从 dim_* 代理键重映射为 ODS 基础表主键 id；无法映射的记录置 NULL 并写
--      ods_fk_remap_audit 审计表；
--   4) 删除 dim_gantry/dim_road/dim_section/dim_toll/dim_org/dim_obu/dim_service_area/dim_location。
-- 依赖：001~009（004 切名完成、009 ODS 主键整型化完成），且 05-identity-v3.sql 已更新为
--      直接读取 zdata_location_dict / ods_szdn_section（不再依赖 dim_location/dim_section）。
-- 幂等：可重复执行；重复执行时映射表为空/已为 ODS id 时保持幂等。
-- ============================================================================
SET search_path TO jl_data01;
BEGIN;

-- ---------- 0. 外键列类型对齐 ODS 主键（org.id 为 integer，原 dim_org 为 smallint） ----------
DO $$
BEGIN
    IF to_regclass('jl_data01.ods_rt_szdn_snapshot_flow_addcode') IS NOT NULL
       AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema='jl_data01' AND table_name='ods_rt_szdn_snapshot_flow_addcode'
                      AND column_name='org_id' AND data_type='smallint') THEN
        ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode ALTER COLUMN org_id TYPE integer;
    END IF;
    IF to_regclass('jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode') IS NOT NULL
       AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema='jl_data01' AND table_name='ods_rt_szdn_snapshot_flow_stationcapture_addcode'
                      AND column_name='org_id' AND data_type='smallint') THEN
        ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode ALTER COLUMN org_id TYPE integer;
    END IF;
END $$;

-- ---------- 1. OBU 外置撤回：流水保留 obu_sn / obu_mac ----------
ALTER TABLE jl_data01.ods_lwzxsfsj_fee_records_01
    ADD COLUMN IF NOT EXISTS obu_sn bytea,
    ADD COLUMN IF NOT EXISTS obu_mac bytea;
ALTER TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01
    ADD COLUMN IF NOT EXISTS obu_sn bytea,
    ADD COLUMN IF NOT EXISTS obu_mac bytea;

DO $$
BEGIN
    IF to_regclass('jl_data01.dim_obu') IS NOT NULL THEN
        UPDATE jl_data01.ods_lwzxsfsj_fee_records_01 f
           SET obu_sn = CASE WHEN ob.obu_sn ~ '^[0-9a-fA-F]{16}$' THEN decode(ob.obu_sn, 'hex') ELSE f.obu_sn END,
               obu_mac = COALESCE(f.obu_mac, ob.obu_mac)
          FROM jl_data01.dim_obu ob
         WHERE f.obu_id = ob.obu_id
           AND f.obu_sn IS NULL;
        UPDATE jl_data01.ods_lwzxsfsj_fee_station_exit_01 f
           SET obu_sn = CASE WHEN ob.obu_sn ~ '^[0-9a-fA-F]{16}$' THEN decode(ob.obu_sn, 'hex') ELSE f.obu_sn END,
               obu_mac = COALESCE(f.obu_mac, ob.obu_mac)
          FROM jl_data01.dim_obu ob
         WHERE f.obu_id = ob.obu_id
           AND f.obu_sn IS NULL;
    END IF;
END $$;

-- ---------- 2. dim_location 补码吸收到 zdata_location_dict（保持 id） ----------
DO $$
BEGIN
    IF to_regclass('jl_data01.dim_location') IS NOT NULL THEN
        INSERT INTO jl_data01.zdata_location_dict
            (id, type, name, raw_code, standard_code, roadcode, roadname,
             sectioncode, sectionname, tollcode, tollname, orgcode, orgname,
             latitude, longitude, pile_no, remark)
        SELECT dl.location_id,
               CASE dl.location_type WHEN 1 THEN 'gantry' WHEN 2 THEN 'toll' WHEN 3 THEN 'service' ELSE 'location' END,
               dl.name,
               dl.location_code,
               dl.location_code,
               s.road_code, s.road_name, s.section_code, s.section_name,
               t.toll_code, t.toll_name, o.org_code, o.org_name,
               dl.lat / 1000000.0, dl.lon / 1000000.0, dl.pile_no,
               'absorbed_from_dim_location'
          FROM jl_data01.dim_location dl
          LEFT JOIN jl_data01.dim_section dsec ON dsec.section_id = dl.section_id
          LEFT JOIN jl_data01.ods_szdn_section s ON s.section_code = dsec.section_code
          LEFT JOIN jl_data01.dim_toll dtol ON dtol.toll_id = dl.toll_id
          LEFT JOIN LATERAL (
              SELECT x.id, x.toll_code, x.toll_name, x.org_code
                FROM jl_data01.ods_szdn_toll x
               WHERE x.toll_code = dtol.toll_code
                  OR x.state_code = dtol.toll_code
                  OR x.state_code_merge = dtol.toll_code
                  OR x.toll_code_merge = dtol.toll_code
                  OR x.hex_code = dtol.toll_code
                  OR EXISTS (
                      SELECT 1 FROM jl_data01.ods_szdn_toll_hex h
                       WHERE h.entollstationid = x.state_code
                         AND (left(h.entolllanehex, 8) = dtol.toll_code OR h.entolllanehex = dtol.toll_code)
                  )
               ORDER BY (x.toll_code = dtol.toll_code) DESC,
                        (x.state_code = dtol.toll_code) DESC,
                        (x.state_code_merge = dtol.toll_code) DESC,
                        (x.toll_code_merge = dtol.toll_code) DESC
               LIMIT 1
          ) t ON true
          LEFT JOIN jl_data01.dim_org dorg ON dorg.org_id = dl.org_id
          LEFT JOIN jl_data01.ods_yhgl_v_base_org o ON o.org_code = dorg.org_code
         WHERE NOT EXISTS (SELECT 1 FROM jl_data01.zdata_location_dict z WHERE z.id = dl.location_id);

        PERFORM setval(pg_get_serial_sequence('jl_data01.zdata_location_dict', 'id'),
                       GREATEST(COALESCE((SELECT max(id) FROM jl_data01.zdata_location_dict), 1), 1), true)
         WHERE pg_get_serial_sequence('jl_data01.zdata_location_dict', 'id') IS NOT NULL;
    END IF;
END $$;

-- ---------- 3/4. 构建 dim -> ODS 主键映射并重映射流水外键（仅在 dim 表仍存在时执行） ----------
DO $$
DECLARE
    r record;
    v_sql text;
BEGIN
    IF to_regclass('jl_data01.dim_toll') IS NULL THEN
        RAISE NOTICE 'dim 表已清理，跳过外键重映射（幂等）';
        RETURN;
    END IF;

    DROP TABLE IF EXISTS pg_temp.ods_map_gantry;
    DROP TABLE IF EXISTS pg_temp.ods_map_toll;
    DROP TABLE IF EXISTS pg_temp.ods_map_section;
    DROP TABLE IF EXISTS pg_temp.ods_map_org;
    DROP TABLE IF EXISTS pg_temp.ods_map_service;

    CREATE TEMP TABLE ods_map_gantry AS
    SELECT d.gantry_id AS old_id,
           COALESCE(d.gantry_code, '') AS dim_code,
           o.id AS new_id
      FROM jl_data01.dim_gantry d
      LEFT JOIN LATERAL (
          SELECT g.id
            FROM jl_data01.ods_szdn_gantry g
           WHERE g.gantry_code = d.gantry_code
              OR g.gantry_code_merge = d.gantry_code
           ORDER BY (g.gantry_code = d.gantry_code) DESC, g.id
           LIMIT 1
      ) o ON true;

    CREATE TEMP TABLE ods_map_toll AS
    SELECT d.toll_id AS old_id,
           COALESCE(d.toll_code, '') AS dim_code,
           o.id AS new_id
      FROM jl_data01.dim_toll d
      LEFT JOIN LATERAL (
          SELECT x.id
            FROM jl_data01.ods_szdn_toll x
           WHERE x.toll_code = d.toll_code
              OR x.state_code = d.toll_code
              OR x.state_code_merge = d.toll_code
              OR x.toll_code_merge = d.toll_code
              OR x.hex_code = d.toll_code
              OR EXISTS (
                  SELECT 1 FROM jl_data01.ods_szdn_toll_hex h
                   WHERE h.entollstationid = x.state_code
                     AND (left(h.entolllanehex, 8) = d.toll_code OR h.entolllanehex = d.toll_code)
              )
           ORDER BY (x.toll_code = d.toll_code) DESC,
                    (x.state_code = d.toll_code) DESC,
                    (x.state_code_merge = d.toll_code) DESC,
                    (x.toll_code_merge = d.toll_code) DESC,
                    x.id
           LIMIT 1
      ) o ON true;

    CREATE TEMP TABLE ods_map_section AS
    SELECT d.section_id AS old_id,
           COALESCE(d.section_code, '') AS dim_code,
           o.id AS new_id
      FROM jl_data01.dim_section d
      LEFT JOIN jl_data01.ods_szdn_section o ON o.section_code = d.section_code;

    CREATE TEMP TABLE ods_map_org AS
    SELECT d.org_id AS old_id,
           COALESCE(d.org_code, '') AS dim_code,
           o.id AS new_id
      FROM jl_data01.dim_org d
      LEFT JOIN jl_data01.ods_yhgl_v_base_org o ON o.org_code = d.org_code;

    CREATE TEMP TABLE ods_map_service AS
    SELECT d.service_id AS old_id,
           COALESCE(d.service_code, '') AS dim_code,
           o.id AS new_id
      FROM jl_data01.dim_service_area d
      LEFT JOIN LATERAL (
          SELECT min(s.id) AS id FROM jl_data01.ods_szdn_service s WHERE s.service_code = d.service_code
      ) o ON true;

    CREATE TABLE IF NOT EXISTS jl_data01.ods_fk_remap_audit (
        flow_table text NOT NULL,
        row_id text NOT NULL,
        fk_column text NOT NULL,
        old_id bigint,
        dim_code text,
        reason text NOT NULL,
        created_at timestamptz DEFAULT now()
    );

    FOR r IN
        SELECT * FROM (VALUES
            ('ods_lwzxsfsj_fee_records_01', 'gantry_id', 'ods_map_gantry'),
            ('ods_lwzxsfsj_fee_records_01', 'entry_station_id', 'ods_map_toll'),
            ('ods_rt_szdn_snapshot_flow_addcode', 'gantry_id', 'ods_map_gantry'),
            ('ods_rt_szdn_snapshot_flow_addcode', 'section_id', 'ods_map_section'),
            ('ods_rt_szdn_snapshot_flow_addcode', 'toll_id', 'ods_map_toll'),
            ('ods_rt_szdn_snapshot_flow_addcode', 'org_id', 'ods_map_org'),
            ('ods_rt_szdn_snapshot_flow_provcapture_addcode', 'gantry_id', 'ods_map_gantry'),
            ('ods_rt_szdn_snapshot_flow_stationcapture_addcode', 'toll_id', 'ods_map_toll'),
            ('ods_rt_szdn_snapshot_flow_stationcapture_addcode', 'org_id', 'ods_map_org'),
            ('ods_lwzxsfsj_fee_station_enter_01', 'entry_station_id', 'ods_map_toll'),
            ('ods_lwzxsfsj_fee_station_exit_01', 'entry_station_id', 'ods_map_toll'),
            ('ods_lwzxsfsj_fee_station_exit_01', 'exit_station_id', 'ods_map_toll'),
            ('zdata_trail_fitting', 'en_station_id', 'ods_map_toll'),
            ('zdata_trail_fitting', 'ex_station_id', 'ods_map_toll'),
            ('ods_cxzt_fwqclls', 'service_id', 'ods_map_service')
        ) AS t(tbl, col, map_tbl)
    LOOP
        CONTINUE WHEN to_regclass('jl_data01.' || r.tbl) IS NULL;
        CONTINUE WHEN NOT EXISTS (
            SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'jl_data01' AND table_name = r.tbl AND column_name = r.col);

        v_sql := format(
            'INSERT INTO jl_data01.ods_fk_remap_audit(flow_table,row_id,fk_column,old_id,dim_code,reason) '
            'SELECT %L, f.big_id::text, %L, f.%I::bigint, m.dim_code, ''unmapped_dim_id'' '
            'FROM jl_data01.%I f LEFT JOIN pg_temp.%I m ON m.old_id = f.%I '
            'WHERE f.%I IS NOT NULL AND m.new_id IS NULL',
            r.tbl, r.col, r.col, r.tbl, r.map_tbl, r.col, r.col);
        EXECUTE v_sql;

        v_sql := format(
            'UPDATE jl_data01.%I f SET %I = NULL WHERE f.%I IS NOT NULL '
            'AND NOT EXISTS (SELECT 1 FROM pg_temp.%I m WHERE m.old_id = f.%I AND m.new_id IS NOT NULL)',
            r.tbl, r.col, r.col, r.map_tbl, r.col);
        EXECUTE v_sql;

        v_sql := format(
            'UPDATE jl_data01.%I f SET %I = m.new_id FROM pg_temp.%I m '
            'WHERE f.%I = m.old_id AND m.new_id IS NOT NULL',
            r.tbl, r.col, r.map_tbl, r.col);
        EXECUTE v_sql;
    END LOOP;
END $$;

-- weight.location_id：dim_location 补码已吸收到 zdata_location_dict 且 id 不变，仅做缺失审计/清理
DO $$
BEGIN
    IF to_regclass('jl_data01.ods_szdn_province_border_vehicle_weight_newstructure') IS NOT NULL THEN
        INSERT INTO jl_data01.ods_fk_remap_audit(flow_table,row_id,fk_column,old_id,dim_code,reason)
        SELECT 'ods_szdn_province_border_vehicle_weight_newstructure', f.big_id::text, 'location_id',
               f.location_id::bigint, NULL, 'location_not_in_zdata_location_dict'
          FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure f
          LEFT JOIN jl_data01.zdata_location_dict z ON z.id = f.location_id
         WHERE f.location_id IS NOT NULL AND z.id IS NULL;
        UPDATE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure f
           SET location_id = NULL
         WHERE f.location_id IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM jl_data01.zdata_location_dict z WHERE z.id = f.location_id);
    END IF;
END $$;

-- snapshot.road_id：ODS 无道路主表，按 73 号评估置 NULL（路段/道路名称从 ods_szdn_section 取）
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema='jl_data01' AND table_name='ods_rt_szdn_snapshot_flow_addcode'
                  AND column_name='road_id') THEN
        UPDATE jl_data01.ods_rt_szdn_snapshot_flow_addcode SET road_id = NULL WHERE road_id IS NOT NULL;
    END IF;
END $$;

-- OBU 外置撤回：obu_id 置 NULL（obu_sn/obu_mac 已保留在流水列）
UPDATE jl_data01.ods_lwzxsfsj_fee_records_01 SET obu_id = NULL WHERE obu_id IS NOT NULL;
UPDATE jl_data01.ods_lwzxsfsj_fee_station_exit_01 SET obu_id = NULL WHERE obu_id IS NOT NULL;

-- 兼容 legacy zdata_trail_tracks（若存在）：en_station_id/ex_station_id 同样映射到 ODS toll.id
DO $$
BEGIN
    IF to_regclass('jl_data01.zdata_trail_tracks') IS NOT NULL
       AND to_regclass('pg_temp.ods_map_toll') IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema='jl_data01' AND table_name='zdata_trail_tracks' AND column_name='en_station_id') THEN
            UPDATE jl_data01.zdata_trail_tracks t SET en_station_id = m.new_id
              FROM pg_temp.ods_map_toll m WHERE t.en_station_id = m.old_id;
        END IF;
        IF EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema='jl_data01' AND table_name='zdata_trail_tracks' AND column_name='ex_station_id') THEN
            UPDATE jl_data01.zdata_trail_tracks t SET ex_station_id = m.new_id
              FROM pg_temp.ods_map_toll m WHERE t.ex_station_id = m.old_id;
        END IF;
    END IF;
END $$;

-- ---------- 5. 删除 dim 表（保留 ODS 为唯一主数据） ----------
DROP TABLE IF EXISTS jl_data01.dim_gantry;
DROP TABLE IF EXISTS jl_data01.dim_road;
DROP TABLE IF EXISTS jl_data01.dim_section;
DROP TABLE IF EXISTS jl_data01.dim_toll;
DROP TABLE IF EXISTS jl_data01.dim_org;
DROP TABLE IF EXISTS jl_data01.dim_obu;
DROP TABLE IF EXISTS jl_data01.dim_service_area;
DROP TABLE IF EXISTS jl_data01.dim_location;

COMMIT;
