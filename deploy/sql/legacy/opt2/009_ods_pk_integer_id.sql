-- ============================================================================
-- @description ODS 基础表主键整型化：主键统一为 id，类型改为合适的整数（smallint/integer）
--              背景：73 号《dim维表重构评估》结论——ODS 基础表作为唯一主数据，
--              流水表只存 ODS 主键；主键当前为 varchar(50)/int8/big_id，宽且命名不一，
--              无法作为窄外键。本脚本把 7 张基础表主键统一为 id + 整数类型。
--              类型选择依据（legacy 基准 docs/jl_data01-26-11-30.sql 实测最大值）：
--                ods_szdn_gantry            1,943  → smallint（上限 32,767）
--                ods_szdn_toll                626  → smallint
--                ods_szdn_section              91  → smallint
--                ods_szdn_service             248  → integer（造数器使用 900000+ 段，smallint 会溢出）
--                ods_szdn_gantry_ip         1,033  → integer（造数器使用 900000+ 段）
--                ods_szdn_toll_station_ip  40,308  → integer（超过 smallint）
--                ods_yhgl_v_base_org       25,423  → integer，且列名 big_id → id
--              幂等：重复执行只输出 skip，不做任何变更。
-- @author kai-cn
-- @date 2026-12-29
-- @usage psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
--              -f deploy/sql/legacy/opt2/009_ods_pk_integer_id.sql
-- @dependencies 001~008（基础表已存在并有数据）；不依赖 dim_*（本脚本不触碰维表）
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 0. 机构表列名统一：big_id -> id ----------
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'jl_data01' AND table_name = 'ods_yhgl_v_base_org'
                AND column_name = 'big_id')
     AND NOT EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'jl_data01' AND table_name = 'ods_yhgl_v_base_org'
                AND column_name = 'id') THEN
    ALTER TABLE jl_data01.ods_yhgl_v_base_org RENAME COLUMN big_id TO id;
    RAISE NOTICE 'ods_yhgl_v_base_org.big_id -> id 已重命名';
  ELSE
    RAISE NOTICE 'ods_yhgl_v_base_org.big_id -> id 无需变更（已为 id 或列缺失）';
  END IF;
END $$;

-- ---------- 1. 主键整型化（含预检：非数值 / 前导零冲突 / 溢出） ----------
DO $$
DECLARE
  r        record;
  v_type   text;
  v_bad    bigint;
  v_dup    bigint;
  v_min    numeric;
  v_max    numeric;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      ('ods_szdn_gantry',           'id', 'smallint', 32767::numeric),
      ('ods_szdn_toll',             'id', 'smallint', 32767::numeric),
      ('ods_szdn_section',          'id', 'smallint', 32767::numeric),
      ('ods_szdn_service',          'id', 'integer',  2147483647::numeric),
      ('ods_szdn_gantry_ip',        'id', 'integer',  2147483647::numeric),
      ('ods_szdn_toll_station_ip',  'id', 'integer',  2147483647::numeric),
      ('ods_yhgl_v_base_org',       'id', 'integer',  2147483647::numeric)
    ) AS t(tbl, col, target_type, max_allowed)
  LOOP
    SELECT c.data_type INTO v_type
      FROM information_schema.columns c
     WHERE c.table_schema = 'jl_data01' AND c.table_name = r.tbl AND c.column_name = r.col;
    IF v_type IS NULL THEN
      RAISE EXCEPTION '预检失败：jl_data01.% 缺少列 %', r.tbl, r.col;
    END IF;

    -- 1.1 非数值（允许前后空白）
    EXECUTE format(
      'SELECT count(*) FROM jl_data01.%I WHERE btrim(%I::text) !~ ''^[0-9]+$''',
      r.tbl, r.col) INTO v_bad;
    IF v_bad > 0 THEN
      RAISE EXCEPTION '预检失败：%.% 有 % 行非纯数字，先清洗再迁移', r.tbl, r.col, v_bad;
    END IF;

    -- 1.2 前导零导致整型化后主键冲突（如 ''001'' 与 ''1''）
    EXECUTE format(
      'SELECT count(*) FROM (SELECT btrim(%I::text)::numeric AS n FROM jl_data01.%I '
      'GROUP BY 1 HAVING count(*) > 1) d', r.col, r.tbl) INTO v_dup;
    IF v_dup > 0 THEN
      RAISE EXCEPTION '预检失败：%.% 整型化后有 % 组重复值（前导零/空格差异），先清洗', r.tbl, r.col, v_dup;
    END IF;

    -- 1.3 溢出与正数校验
    EXECUTE format('SELECT min(btrim(%I::text)::numeric), max(btrim(%I::text)::numeric) FROM jl_data01.%I',
                   r.col, r.col, r.tbl) INTO v_min, v_max;
    IF v_max > r.max_allowed THEN
      RAISE EXCEPTION '预检失败：%.% 最大值 % 超过 % 上限 %', r.tbl, r.col, v_max, r.target_type, r.max_allowed;
    END IF;
    IF v_min < 0 THEN
      RAISE EXCEPTION '预检失败：%.% 存在负值 %，主键不应为负', r.tbl, r.col, v_min;
    END IF;

    IF v_type = r.target_type THEN
      RAISE NOTICE 'skip %.%：已是 %（min=% max=%）', r.tbl, r.col, v_type, v_min, v_max;
      CONTINUE;
    END IF;

    EXECUTE format('ALTER TABLE jl_data01.%I ALTER COLUMN %I TYPE %s USING btrim(%I::text)::%s',
                   r.tbl, r.col, r.target_type, r.col, r.target_type);
    RAISE NOTICE 'alter %.%：% -> %（min=% max=%）', r.tbl, r.col, v_type, r.target_type, v_min, v_max;
  END LOOP;
END $$;

-- ---------- 2. 主键正数约束（幂等） ----------
DO $$
DECLARE
  r record;
  v_exists boolean;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      ('ods_szdn_gantry'), ('ods_szdn_toll'), ('ods_szdn_section'),
      ('ods_szdn_service'), ('ods_szdn_gantry_ip'), ('ods_szdn_toll_station_ip'),
      ('ods_yhgl_v_base_org')
    ) AS t(tbl)
  LOOP
    SELECT EXISTS (SELECT 1 FROM pg_constraint
                    WHERE conname = r.tbl || '_id_positive'
                      AND conrelid = format('jl_data01.%I', r.tbl)::regclass) INTO v_exists;
    IF v_exists THEN
      RAISE NOTICE 'skip 约束 %', r.tbl || '_id_positive';
      CONTINUE;
    END IF;
    EXECUTE format('ALTER TABLE jl_data01.%I ADD CONSTRAINT %I CHECK (id > 0)',
                   r.tbl, r.tbl || '_id_positive');
    RAISE NOTICE 'add 约束 %', r.tbl || '_id_positive';
  END LOOP;
END $$;

-- ---------- 3. 自增序列 + 默认值（供新插入使用；起始值 = 当前 max + 1000） ----------
DO $$
DECLARE
  r      record;
  v_max  bigint;
  v_seq  text;
  v_def  text;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      ('ods_szdn_gantry', 'smallint'),
      ('ods_szdn_toll', 'smallint'),
      ('ods_szdn_section', 'smallint'),
      ('ods_szdn_service', 'integer'),
      ('ods_szdn_gantry_ip', 'integer'),
      ('ods_szdn_toll_station_ip', 'integer'),
      ('ods_yhgl_v_base_org', 'integer')
    ) AS t(tbl, typ)
  LOOP
    v_seq := r.tbl || '_id_seq';
    EXECUTE format('CREATE SEQUENCE IF NOT EXISTS jl_data01.%I AS %s', v_seq, r.typ);
    EXECUTE format('ALTER SEQUENCE jl_data01.%I OWNED BY jl_data01.%I.id', v_seq, r.tbl);
    EXECUTE format('SELECT coalesce(max(id), 0)::bigint FROM jl_data01.%I', r.tbl) INTO v_max;

    SELECT column_default INTO v_def
      FROM information_schema.columns
     WHERE table_schema = 'jl_data01' AND table_name = r.tbl AND column_name = 'id';

    IF v_def LIKE 'nextval%' THEN
      RAISE NOTICE 'skip 序列 %（默认值已存在：%）', v_seq, v_def;
    ELSE
      -- 起点取 max + 1000，给现网真实主键留出间隔；重复执行不会回拨已推进的序列
      EXECUTE format('SELECT setval(''jl_data01.%I'', %s, false)', v_seq, v_max + 1000);
      EXECUTE format('ALTER TABLE jl_data01.%I ALTER COLUMN id SET DEFAULT nextval(''jl_data01.%I''::regclass)',
                     r.tbl, v_seq);
      RAISE NOTICE 'init 序列 % 起点 %', v_seq, v_max + 1000;
    END IF;
  END LOOP;
END $$;

-- ---------- 4. 列注释 ----------
COMMENT ON COLUMN jl_data01.ods_szdn_gantry.id IS '主键（整型，smallint）';
COMMENT ON COLUMN jl_data01.ods_szdn_toll.id IS '主键（整型，smallint）';
COMMENT ON COLUMN jl_data01.ods_szdn_section.id IS '主键（整型，smallint）';
COMMENT ON COLUMN jl_data01.ods_szdn_service.id IS '主键（整型，integer）';
COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.id IS '主键（整型，integer）';
COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.id IS '主键（整型，integer）';
COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.id IS '主键（整型，integer，原 big_id）';

-- ---------- 5. 验收查询 ----------
SELECT c.table_name,
       c.column_name,
       c.data_type,
       c.column_default IS NOT NULL AS has_default
FROM information_schema.columns c
WHERE c.table_schema = 'jl_data01'
  AND c.column_name = 'id'
  AND c.table_name IN ('ods_szdn_gantry', 'ods_szdn_toll', 'ods_szdn_section',
                       'ods_szdn_service', 'ods_szdn_gantry_ip', 'ods_szdn_toll_station_ip',
                       'ods_yhgl_v_base_org')
ORDER BY c.table_name;
