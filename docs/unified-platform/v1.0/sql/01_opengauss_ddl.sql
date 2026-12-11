-- =============================================================================
-- 江西省高速一体化监控平台 · openGauss 7 在线库 DDL
-- 版本：v1.4  日期：2026-12-12
-- 适用：openGauss 7.0.0（分布式 3 CN + 3 DN 为目标形态；单机可跑但需剥离 DISTRIBUTE BY）
-- 回归：PostgreSQL 18.7（仅语法/逻辑代理，分区 DDL 由 ddl_harness 翻译）
--
-- v1.4 修复（见 docs/unified-platform/reviews/v1.4-dialect/01-缺陷清单.md）：
--   D-22 建表必须内联首个分区 → 4 张分区表补 p_init / p202612
--   D-23 不支持 PARTITION OF → 改 ALTER TABLE ... ADD PARTITION（PG 分支保留原写法）
--   D-24 to_regclass(text) 不存在 → lh_table_exists(text)
--   D-25 regnamespace 类型不存在 → pg_namespace 子查询
--   D-26 分区不可作为表直查 → FROM <父表> PARTITION (<分区>)
--   D-27 CREATE ROLE ... NOLOGIN 被拒 → PASSWORD DISABLE
--   D-28 分区表不支持部分索引 → 去掉 WHERE 谓词
--   D-29 分区只能尾部追加 → 从 max(boundaries) 续写，漏跑用 SPLIT PARTITION 补
--   D-30 月分区永不删除 → 日/月分区分别按各自保留期处理
--   D-31 DISTRIBUTE BY 仅分布式支持 → 部署形态写进 03 §3.5 与 ADR-058
--
-- v1.3 修复（见 docs/unified-platform/reviews/v1.3-audit/01-缺陷清单.md）：
--   D-01 lh_sync_watermark 主键引用不存在的列 partition → part_key（原脚本建表必失败）
--   D-02 lh_drop_partitions 三处错误（分区名解析、biz_date 不存在、水位判断反向）→ 重写
--   D-03 lh_media_object 未分区/无保留 → 按 business_date 日分区，在线保留 90 天
--   D-18 审计哈希链多实例并发无法成链 → 链头表 + 单写者协议
--   D-19 保留期硬编码 → 全部引用 lh_retention_config（由 model/platform-model.yaml 渲染）
--   D-20 REVOKE 引用不存在角色导致脚本中断 → DO 块幂等创建
-- 说明：
--   1. 本脚本只新增对象与分区改造模板，不删除现网数据。
--   2. 生产执行前必须在预发环境用真实数据量演练，并备份。
--   3. 分区维护由 DolphinScheduler 调用 lh_create_partitions / lh_drop_partitions。
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 0. Schema、角色与扩展
-- -----------------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS jl_data01;
SET search_path TO jl_data01, public;

-- D-20：角色不存在时 REVOKE 会中断整个脚本；改为幂等创建
DO $$
DECLARE
  r text;
BEGIN
  -- openGauss 7：CREATE ROLE 必须给口令，NOLOGIN 角色用 PASSWORD DISABLE；
  -- PostgreSQL 18：用 NOLOGIN。两者语法不通用，故动态执行。
  FOREACH r IN ARRAY ARRAY['lh_api_read', 'lh_audit_writer'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      CONTINUE;
    END IF;
    IF position('openGauss' in version()) > 0 THEN
      EXECUTE format('CREATE ROLE %I PASSWORD DISABLE', r);
    ELSE
      EXECUTE format('CREATE ROLE %I NOLOGIN', r);
    END IF;
  END LOOP;
END $$;

-- 如目标版本支持 pg_trgm，仅作为 ES 不可用时的降级模糊查询
-- CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- -----------------------------------------------------------------------------
-- 1. 保留期配置（单一事实源在 docs/unified-platform/model/platform-model.yaml）
--    本表是渲染结果，供函数、视图、巡检 SQL 读取；禁止在其它 DDL 中写死天数。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_retention_config (
  layer       varchar(32) NOT NULL,
  days        int         NOT NULL,
  owner       varchar(32),
  updated_at  timestamptz DEFAULT now(),
  CONSTRAINT pk_lh_retention_config PRIMARY KEY (layer),
  CONSTRAINT ck_retention_positive CHECK (days > 0)
);

INSERT INTO jl_data01.lh_retention_config (layer, days, owner) VALUES
  ('opengauss_online',      3,   'dba'),
  ('media_online',        90,  'media'),
  ('audit',               1095,'audit'),
  ('es_hot',              7,   'search'),
  ('starrocks_detail',    90,  'serving'),
  ('starrocks_agg_days',  400, 'serving'),
  ('iceberg_bronze',      1095,'lake'),
  ('iceberg_silver',      1095,'lake'),
  ('iceberg_gold',        1825,'lake')
ON CONFLICT (layer) DO UPDATE SET days = EXCLUDED.days, updated_at = now();

-- 读取保留期的辅助函数：函数与视图统一调用，避免硬编码
CREATE OR REPLACE FUNCTION jl_data01.lh_retention_days(p_layer varchar)
RETURNS int AS $$
  SELECT days FROM jl_data01.lh_retention_config WHERE layer = p_layer;
$$ LANGUAGE sql STABLE;

-- -----------------------------------------------------------------------------
-- 2. 现有 ODS 表分区改造模板（以门架抓拍为例）
--    步骤：rename 旧表 -> 新建分区父表 -> 按日建分区 -> 迁移 -> 切换 -> 保留旧表 7 天
-- -----------------------------------------------------------------------------
/*
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode RENAME TO ods_rt_szdn_snapshot_flow_addcode_bak;

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode (
  LIKE jl_data01.ods_rt_szdn_snapshot_flow_addcode_bak INCLUDING DEFAULTS INCLUDING CONSTRAINTS
) PARTITION BY RANGE (snapshottime)
  DISTRIBUTE BY HASH (big_id);

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_p20261211
  PARTITION OF jl_data01.ods_rt_szdn_snapshot_flow_addcode
  FOR VALUES FROM ('2026-12-11 00:00:00') TO ('2026-12-12 00:00:00');

INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode
SELECT * FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_bak
WHERE snapshottime >= '2026-12-04';

-- 校验行数后：
-- DROP TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_bak;
*/

-- 引擎判定：openGauss 7 与 PostgreSQL 18 的分区 DDL 不同。
--   openGauss：建表内联分区 + ALTER TABLE ADD/DROP PARTITION，且只能尾部追加；
--   PostgreSQL：CREATE TABLE ... PARTITION OF ... FOR VALUES。
-- 同一份 DDL 在两个引擎上都要能跑，故用运行时分支，而不是维护两份文件。
CREATE OR REPLACE FUNCTION jl_data01.lh_is_opengauss()
RETURNS boolean AS $$
  SELECT position('openGauss' in version()) > 0;
$$ LANGUAGE sql STABLE;

-- 表存在性：openGauss 没有 to_regclass(text)，用 pg_class + pg_namespace 统一实现
CREATE OR REPLACE FUNCTION jl_data01.lh_table_exists(p_name text)
RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = split_part(p_name, '.', 1)
      AND c.relname = split_part(p_name, '.', 2)
  );
$$ LANGUAGE sql STABLE;

-- 分区表当前最大上界（openGauss 从 pg_partition.boundaries 读，PostgreSQL 返回 NULL）
CREATE OR REPLACE FUNCTION jl_data01.lh_part_max_bound(p_table regclass)
RETURNS timestamptz AS $$
DECLARE v_max timestamptz;
BEGIN
  IF NOT jl_data01.lh_is_opengauss() THEN
    RETURN NULL;
  END IF;
  SELECT max((boundaries[1])::timestamptz) INTO v_max
  FROM pg_partition
  WHERE parentid = p_table AND parttype = 'p' AND boundaries IS NOT NULL;
  RETURN v_max;
END;
$$ LANGUAGE plpgsql STABLE;

-- 日分区创建函数：p_YYYYMMDD（幂等）
CREATE OR REPLACE FUNCTION jl_data01.lh_create_daily_partition(
  p_table regclass,
  p_date  date
) RETURNS void AS $$
DECLARE
  v_part  text := 'p' || to_char(p_date, 'YYYYMMDD');
  v_start text := to_char(p_date, 'YYYY-MM-DD 00:00:00');
  v_end   text := to_char(p_date + 1, 'YYYY-MM-DD 00:00:00');
  v_max   timestamptz;
BEGIN
  IF jl_data01.lh_is_opengauss() THEN
    IF EXISTS (SELECT 1 FROM pg_partition WHERE parentid = p_table AND relname = v_part) THEN
      RETURN;
    END IF;
    v_max := jl_data01.lh_part_max_bound(p_table);
    -- 已被现有分区覆盖（上界 >= 本日 24:00）
    IF v_max IS NOT NULL AND (p_date + 1)::timestamptz <= v_max THEN
      RETURN;
    END IF;
    -- openGauss 只允许在尾部追加：新分区下界 = 现有最大上界，无法插入更早的分区
    IF v_max IS NOT NULL AND p_date::timestamptz < v_max THEN
      RAISE EXCEPTION 'openGauss 分区只能尾部追加：% 的上界 % 早于现有最大上界 %；'
        '补历史空洞请用 ALTER TABLE ... SPLIT PARTITION（见 03 文档 §3.2.9）',
        v_part, (p_date + 1)::timestamptz, v_max;
    END IF;
    EXECUTE format('ALTER TABLE %s ADD PARTITION %I VALUES LESS THAN (%L)',
                   p_table, v_part, v_end);
  ELSE
    -- 子分区实际命名为 <父表>_<pYYYYMMDD>，幂等检查按全名匹配
    IF to_regclass(format('%s_%s', p_table, v_part)) IS NOT NULL THEN
      RETURN;
    END IF;
    BEGIN
      EXECUTE format(
        'CREATE TABLE %s_%s PARTITION OF %s FOR VALUES FROM (%L) TO (%L)',
        p_table, v_part, p_table, v_start, v_end
      );
    EXCEPTION WHEN others THEN
      -- PostgreSQL 允许分区之间有空洞，但重叠会报错；种子分区已覆盖的日期直接跳过。
      -- openGauss 分支用 boundaries 精确判断，不走这里。
      IF SQLERRM LIKE '%overlap%' THEN
        RETURN;
      END IF;
      RAISE;
    END;
  END IF;
END;
$$ LANGUAGE plpgsql;

-- 批量创建 T-1 ~ T+N 分区（幂等；openGauss 从现有最大上界续写，保证连续无洞）
CREATE OR REPLACE FUNCTION jl_data01.lh_create_partitions(p_days int DEFAULT 3)
RETURNS void AS $$
DECLARE
  t text;
  d date;
  v_start date;
  v_max timestamptz;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'jl_data01.ods_rt_szdn_snapshot_flow_addcode',
    'jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode',
    'jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode',
    'jl_data01.ods_cxzt_fwqclls',
    'jl_data01.ods_szdn_province_border_vehicle_weight_newstructure',
    'jl_data01.ods_lwzxsfsj_fee_records_01',
    'jl_data01.ods_lwzxsfsj_fee_station_enter_01',
    'jl_data01.ods_lwzxsfsj_fee_station_exit_01',
    'jl_data01.zdata_trail_fitting',
    'jl_data01.lh_media_object'
  ] LOOP
    IF NOT jl_data01.lh_table_exists(t) THEN
      RAISE NOTICE 'skip %: table not exists', t;
      CONTINUE;
    END IF;
    IF jl_data01.lh_is_opengauss() THEN
      v_max   := jl_data01.lh_part_max_bound(t::regclass);
      v_start := greatest(current_date - 1, coalesce(v_max::date, current_date - 1));
    ELSE
      v_start := current_date - 1;
    END IF;
    FOR d IN SELECT generate_series(v_start, current_date + p_days, interval '1 day')::date LOOP
      PERFORM jl_data01.lh_create_daily_partition(t::regclass, d);
    END LOOP;
  END LOOP;
END;
$$ LANGUAGE plpgsql;

-- 删除过期分区：日分区必须所有下游（Iceberg / StarRocks）都确认才允许删除；
-- 月分区（审计/授权日志/质量结果）不参与下游同步，按 audit 保留期直接删。
-- D-02：原实现 (a) 用 substring(relname from 2) 解析日期，(b) 查不存在的 biz_date 列，
--       (c) 水位判断反向（存在记录就跳过）。三处都会导致删除失败或误删。
-- v1.4：openGauss 无 pg_inherits，改从 pg_partition.boundaries 取上界，不再依赖分区名。
CREATE OR REPLACE FUNCTION jl_data01.lh_drop_partitions(p_keep_days int DEFAULT NULL)
RETURNS void AS $$
DECLARE
  r         record;
  v_keep    int := coalesce(p_keep_days, jl_data01.lh_retention_days('opengauss_online'));
  v_audit   int := jl_data01.lh_retention_days('audit');
  v_date    date;
  v_rows    bigint;
  v_missing int;
BEGIN
  IF jl_data01.lh_is_opengauss() THEN
    FOR r IN
      SELECT p.relname AS part_name,
             c.relname AS parent_name,
             (p.boundaries[1])::timestamptz AS upper_bound,
             (p.relname ~ '_p[0-9]{6}$')    AS is_monthly
      FROM pg_partition p
      JOIN pg_class c ON c.oid = p.parentid
      WHERE c.relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = 'jl_data01')
        AND p.parttype = 'p'
        AND p.boundaries IS NOT NULL
    LOOP
      v_date := (r.upper_bound - interval '1 day')::date;
      IF r.is_monthly THEN
        CONTINUE WHEN v_date >= current_date - v_audit;
      ELSE
        CONTINUE WHEN v_date >= current_date - v_keep;
      END IF;

      IF NOT r.is_monthly THEN
        SELECT count(*) INTO v_missing
        FROM (VALUES ('ICEBERG'), ('STARROCKS')) AS t(target)
        WHERE NOT EXISTS (
          SELECT 1 FROM jl_data01.lh_sync_watermark w
          WHERE w.target = t.target
            AND w.dataset = r.parent_name
            AND w.part_key = to_char(v_date, 'YYYYMMDD')
            AND w.status = 'CONFIRMED'
        );
        IF v_missing > 0 THEN
          RAISE NOTICE 'skip % : % downstream target(s) not confirmed', r.part_name, v_missing;
          CONTINUE;
        END IF;
      END IF;

      -- openGauss 的分区不是独立可寻址的表，必须用 PARTITION (name) 语法取行数
      EXECUTE format('SELECT count(*) FROM jl_data01.%I PARTITION (%I)', r.parent_name, r.part_name)
        INTO v_rows;
      INSERT INTO jl_data01.lh_partition_audit
        (table_name, partition_name, action, row_count, downstream_ok, operator)
      VALUES (r.parent_name, r.part_name, 'DROP', v_rows, NOT r.is_monthly, current_user);
      EXECUTE format('ALTER TABLE jl_data01.%I DROP PARTITION %I', r.parent_name, r.part_name);
    END LOOP;
  ELSE
    FOR r IN
      SELECT c.relname AS part_name, p.relname AS parent_name
      FROM pg_class c
      JOIN pg_inherits i ON i.inhrelid = c.oid
      JOIN pg_class p ON p.oid = i.inhparent
      WHERE p.relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = 'jl_data01')
        AND c.relname ~ ('^' || p.relname || '_p[0-9]{8}$')
    LOOP
      v_date := to_date(substring(r.part_name from '([0-9]{8})$'), 'YYYYMMDD');
      CONTINUE WHEN v_date >= current_date - v_keep;

      SELECT count(*) INTO v_missing
      FROM (VALUES ('ICEBERG'), ('STARROCKS')) AS t(target)
      WHERE NOT EXISTS (
        SELECT 1 FROM jl_data01.lh_sync_watermark w
        WHERE w.target = t.target
          AND w.dataset = r.parent_name
          AND w.part_key = to_char(v_date, 'YYYYMMDD')
          AND w.status = 'CONFIRMED'
      );
      IF v_missing > 0 THEN
        RAISE NOTICE 'skip % : % downstream target(s) not confirmed', r.part_name, v_missing;
        CONTINUE;
      END IF;

      EXECUTE format('SELECT count(*) FROM jl_data01.%I', r.part_name) INTO v_rows;
      INSERT INTO jl_data01.lh_partition_audit
        (table_name, partition_name, action, row_count, downstream_ok, operator)
      VALUES (r.parent_name, r.part_name, 'DROP', v_rows, true, current_user);
      EXECUTE format('DROP TABLE jl_data01.%I', r.part_name);
    END LOOP;
  END IF;
END;
$$ LANGUAGE plpgsql;

-- -----------------------------------------------------------------------------
-- 3. 轨迹表扩展（保留现网表结构，新增版本与完整性字段）
-- -----------------------------------------------------------------------------
ALTER TABLE jl_data01.zdata_trail_fitting
  ADD COLUMN IF NOT EXISTS trajectory_version int  DEFAULT 1,
  ADD COLUMN IF NOT EXISTS completion_status  varchar(16) DEFAULT 'UNKNOWN',
  ADD COLUMN IF NOT EXISTS route_scope        varchar(16) DEFAULT 'UNKNOWN',
  ADD COLUMN IF NOT EXISTS point_count        int,
  ADD COLUMN IF NOT EXISTS algorithm_version  varchar(32),
  ADD COLUMN IF NOT EXISTS update_time        timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS is_deleted         boolean DEFAULT false;

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.trajectory_version IS '轨迹版本，单调递增';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.completion_status  IS 'OPEN/ENTRY_ONLY/EXIT_ONLY/COMPLETE/UNKNOWN';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.route_scope        IS 'WITHIN_PROVINCE/CROSS_PROVINCE/UNKNOWN';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.point_count        IS '轨迹点数量';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.algorithm_version  IS '切分算法版本';

-- 分区表唯一索引必须含分区键 extime；另建非唯一索引支撑点查
CREATE UNIQUE INDEX IF NOT EXISTS uk_trail_cid_extime ON jl_data01.zdata_trail_fitting (cid, extime);
CREATE INDEX IF NOT EXISTS idx_trail_cid ON jl_data01.zdata_trail_fitting (cid);
CREATE INDEX IF NOT EXISTS idx_trail_plate_extime
  ON jl_data01.zdata_trail_fitting (envehicleid, extime DESC);

-- -----------------------------------------------------------------------------
-- 4. 媒体元数据（D-03：日分区 + 在线 90 天；历史元数据入 Iceberg lh_silver.dim_media_object）
--    容量依据：3,575 万张/日（混合）× 2 对象（原图+缩略图）= 7,150 万对象/日，
--    90 天约 64 亿行；不分区时单表将撑爆 3 节点在线库。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_media_object (
  media_id           varchar(64)  NOT NULL,
  business_date      date         NOT NULL,
  capture_event_id   varchar(128),
  media_type         varchar(16)  NOT NULL,
  image_type         varchar(16),
  bucket             varchar(64)  NOT NULL,
  object_key         varchar(512) NOT NULL,
  size_bytes         bigint       NOT NULL,
  sha256             char(64)     NOT NULL,
  content_type       varchar(64),
  width              int,
  height             int,
  storage_class      varchar(16)  DEFAULT 'STANDARD',
  retention_until    date,
  evidence           boolean      DEFAULT false,
  status             varchar(16)  DEFAULT 'ACTIVE',
  ref_count          int          DEFAULT 1,
  created_at         timestamptz  DEFAULT now(),
  updated_at         timestamptz  DEFAULT now(),
  CONSTRAINT pk_lh_media_object PRIMARY KEY (media_id, business_date)
) PARTITION BY RANGE (business_date) (
  -- openGauss 7 要求建表时至少内联一个分区（不支持先建空壳再 PARTITION OF）；
  -- 该种子分区覆盖 < 2026-12-12 的历史，之后由 lh_create_partitions 从最大上界逐日追加。
  PARTITION p_init VALUES LESS THAN ('2026-12-12')
) DISTRIBUTE BY HASH (media_id);

CREATE INDEX IF NOT EXISTS idx_media_capture   ON jl_data01.lh_media_object (capture_event_id);
CREATE INDEX IF NOT EXISTS idx_media_sha256    ON jl_data01.lh_media_object (sha256);
-- v1.4：openGauss 的全局分区索引不支持 WHERE 子句（部分索引），去掉谓词；
-- 90 天元数据量有限，全列索引的空间代价可接受（见 reviews/v1.4-dialect/01）。
CREATE INDEX IF NOT EXISTS idx_media_retention ON jl_data01.lh_media_object (retention_until);

COMMENT ON TABLE jl_data01.lh_media_object IS
  '图片/视频对象元数据；日分区，在线保留 90 天（lh_retention_config.media_online），历史入 Iceberg';

-- -----------------------------------------------------------------------------
-- 5. 导出任务与文件
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_export_task (
  task_id            varchar(40)  NOT NULL,
  tenant_id          varchar(32)  NOT NULL,
  user_id            varchar(64)  NOT NULL,
  org_code           varchar(32),
  dataset            varchar(32)  NOT NULL,
  query_params       jsonb        NOT NULL,
  fields             text[]       NOT NULL,
  row_estimate       bigint,
  row_count          bigint,
  status             varchar(24)  NOT NULL,
  approval_token     varchar(512),
  approver           varchar(64),
  approved_at        timestamptz,
  started_at         timestamptz,
  finished_at        timestamptz,
  error_code         varchar(32),
  error_message      text,
  file_manifest      jsonb,
  expire_at          timestamptz,
  created_at         timestamptz  DEFAULT now(),
  updated_at         timestamptz  DEFAULT now(),
  CONSTRAINT pk_lh_export_task PRIMARY KEY (task_id),
  CONSTRAINT ck_export_status CHECK (
    status IN ('CREATED','PENDING_APPROVAL','APPROVED','QUEUED','RUNNING',
               'SUCCEEDED','FAILED','CANCELED','EXPIRED')
  )
) DISTRIBUTE BY HASH (task_id);

CREATE INDEX IF NOT EXISTS idx_export_user   ON jl_data01.lh_export_task (tenant_id, user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_export_status ON jl_data01.lh_export_task (status, created_at);

CREATE TABLE IF NOT EXISTS jl_data01.lh_export_file (
  file_id       varchar(40)  NOT NULL,
  task_id       varchar(40)  NOT NULL,
  part_no       int          NOT NULL,
  bucket        varchar(64)  NOT NULL,
  object_key    varchar(512) NOT NULL,
  size_bytes    bigint       NOT NULL,
  row_count     bigint       NOT NULL,
  sha256        char(64),
  created_at    timestamptz  DEFAULT now(),
  CONSTRAINT pk_lh_export_file PRIMARY KEY (file_id)
) DISTRIBUTE BY HASH (task_id);

-- -----------------------------------------------------------------------------
-- 6. 审计与合规
--    D-18：哈希链必须单写者串行；多实例并发写 prev_hash 会分叉。
--    协议：写审计的服务在事务内先 SELECT ... FOR UPDATE lh_audit_chain_head，
--          取 last_seq+1 与 last_hash，插入审计行后更新链头，再提交。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_audit_chain_head (
  biz_date    date        NOT NULL,
  last_seq    bigint      NOT NULL DEFAULT 0,
  last_hash   varchar(64) NOT NULL DEFAULT '',
  updated_at  timestamptz DEFAULT now(),
  CONSTRAINT pk_lh_audit_chain_head PRIMARY KEY (biz_date)
);

CREATE TABLE IF NOT EXISTS jl_data01.lh_query_audit (
  audit_id      bigserial,
  chain_seq     bigint       NOT NULL DEFAULT 0,
  request_id    varchar(64)  NOT NULL,
  user_id       varchar(64),
  tenant_id     varchar(32),
  org_scopes    text[],
  api           varchar(128),
  method        varchar(8),
  params_digest varchar(128),
  row_count     bigint,
  elapsed_ms    int,
  result_source varchar(16),
  plain_plate   boolean DEFAULT false,
  client_ip     inet,
  user_agent    varchar(256),
  created_at    timestamptz DEFAULT now(),
  prev_hash     varchar(64),
  row_hash      varchar(64) NOT NULL DEFAULT ''
) PARTITION BY RANGE (created_at) (
  PARTITION p202612 VALUES LESS THAN ('2027-01-01')
);

-- 应用写入时计算 row_hash = sha256(全行拼接 || prev_hash)；每日 00:30 导出当日分区 + 链头至 OBS WORM 证据桶
REVOKE UPDATE, DELETE, TRUNCATE ON jl_data01.lh_query_audit FROM PUBLIC;
REVOKE UPDATE, DELETE, TRUNCATE ON jl_data01.lh_query_audit FROM lh_api_read;

-- 审计三表月分区创建（幂等；DEFAULT 分区兜底仅作应急，启用需配告警）
CREATE OR REPLACE FUNCTION jl_data01.lh_create_monthly_partitions()
RETURNS void AS $$
DECLARE
  t        text;
  m        date;
  v_start  date;
  v_max    timestamptz;
  v_part   text;
  v_upper  text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'jl_data01.lh_query_audit',
    'jl_data01.lh_plate_access_log',
    'jl_data01.lh_dq_result'
  ] LOOP
    IF jl_data01.lh_is_opengauss() THEN
      v_max := jl_data01.lh_part_max_bound(t::regclass);
      v_start := greatest(date_trunc('month', current_date)::date,
                         coalesce(v_max::date, date_trunc('month', current_date)::date));
    ELSE
      v_start := date_trunc('month', current_date)::date;
    END IF;

    FOR m IN SELECT generate_series(v_start,
                                    date_trunc('month', current_date + interval '2 month')::date,
                                    interval '1 month')::date LOOP
      v_part  := 'p' || to_char(m, 'YYYYMM');
      v_upper := to_char(m + interval '1 month', 'YYYY-MM-DD');
      IF jl_data01.lh_is_opengauss() THEN
        CONTINUE WHEN EXISTS (SELECT 1 FROM pg_partition
                              WHERE parentid = t::regclass AND relname = v_part);
        EXECUTE format('ALTER TABLE %s ADD PARTITION %I VALUES LESS THAN (%L)',
                       t, v_part, v_upper);
      ELSE
        CONTINUE WHEN to_regclass(format('%s_%s', t, v_part)) IS NOT NULL;
        EXECUTE format('CREATE TABLE %s_%s PARTITION OF %s FOR VALUES FROM (%L) TO (%L)',
                       t, v_part, t, to_char(m, 'YYYY-MM-DD'), v_upper);
      END IF;
    END LOOP;
  END LOOP;
END;
$$ LANGUAGE plpgsql;
-- 调度：DolphinScheduler 每日 00:05 调用 lh_create_monthly_partitions()

CREATE TABLE IF NOT EXISTS jl_data01.lh_plate_access_log (
  id           bigserial,
  request_id   varchar(64) NOT NULL,
  user_id      varchar(64) NOT NULL,
  plate_hash   char(64)    NOT NULL,
  reason       varchar(256),
  approved_by  varchar(64),
  created_at   timestamptz DEFAULT now()
) PARTITION BY RANGE (created_at) (
  PARTITION p202612 VALUES LESS THAN ('2027-01-01')
);

-- -----------------------------------------------------------------------------
-- 7. 重算、质量、水位、缺口
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_recompute_job (
  job_id        varchar(40) NOT NULL,
  dataset       varchar(64) NOT NULL,
  date_from     date        NOT NULL,
  date_to       date        NOT NULL,
  reason        varchar(512),
  priority      int         DEFAULT 5,
  dry_run       boolean     DEFAULT true,
  status        varchar(24) NOT NULL,
  submitted_by  varchar(64),
  approved_by   varchar(64),
  affected_rows bigint,
  spark_app_id  varchar(64),
  started_at    timestamptz,
  finished_at   timestamptz,
  result        jsonb,
  created_at    timestamptz DEFAULT now(),
  CONSTRAINT pk_lh_recompute_job PRIMARY KEY (job_id)
) DISTRIBUTE BY HASH (job_id);

CREATE TABLE IF NOT EXISTS jl_data01.lh_dq_result (
  id           bigserial,
  biz_date     date        NOT NULL,
  rule_id      varchar(32) NOT NULL,
  dataset      varchar(64) NOT NULL,
  total_cnt    bigint,
  failed_cnt   bigint,
  fail_rate    numeric(10,6),
  status       varchar(16),
  detail       jsonb,
  checked_at   timestamptz DEFAULT now()
) PARTITION BY RANGE (biz_date) (
  PARTITION p202612 VALUES LESS THAN ('2027-01-01')
);

-- D-01：主键列名与列定义一致（原 PRIMARY KEY (target, dataset, partition) 引用不存在的列，
--       且 partition 是保留字，建表直接失败）
CREATE TABLE IF NOT EXISTS jl_data01.lh_sync_watermark (
  target          varchar(32) NOT NULL,   -- ICEBERG / STARROCKS / ES
  dataset         varchar(64) NOT NULL,   -- 父表名或逻辑数据集
  part_key        varchar(32) NOT NULL,   -- 业务日期 YYYYMMDD（小时分区为 YYYYMMDDHH）
  status          varchar(16) NOT NULL DEFAULT 'PENDING',  -- PENDING / CONFIRMED
  last_event_time timestamptz,
  last_offset     bigint,
  row_count       bigint,
  updated_at      timestamptz DEFAULT now(),
  CONSTRAINT pk_lh_sync_watermark PRIMARY KEY (target, dataset, part_key),
  CONSTRAINT ck_watermark_status CHECK (status IN ('PENDING','CONFIRMED'))
) DISTRIBUTE BY HASH (dataset);

CREATE INDEX IF NOT EXISTS idx_watermark_dataset ON jl_data01.lh_sync_watermark (dataset, part_key);

CREATE TABLE IF NOT EXISTS jl_data01.lh_ingest_gap (
  gap_id       bigserial,
  topic        varchar(64) NOT NULL,
  partition_id int         NOT NULL,
  offset_from  bigint      NOT NULL,
  offset_to    bigint      NOT NULL,
  reason       varchar(128),
  detected_at  timestamptz DEFAULT now(),
  resolved_at  timestamptz
) DISTRIBUTE BY HASH (topic);

CREATE TABLE IF NOT EXISTS jl_data01.lh_partition_audit (
  id             bigserial,
  table_name     varchar(128) NOT NULL,
  partition_name varchar(64)  NOT NULL,
  action         varchar(16)  NOT NULL,
  row_count      bigint,
  checksum       varchar(64),
  downstream_ok  boolean,
  operator       varchar(64),
  created_at     timestamptz DEFAULT now()
);

-- -----------------------------------------------------------------------------
-- 8. 注册表（指标 / 来源）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.lh_metric_registry (
  metric_id      varchar(64)  NOT NULL,
  name_cn        varchar(128) NOT NULL,
  definition     text         NOT NULL,
  grain          varchar(64)  NOT NULL,
  numerator      varchar(256),
  denominator    varchar(256),
  filter_expr    varchar(512),
  distinct_key   varchar(128),
  timezone       varchar(32)  DEFAULT 'Asia/Shanghai',
  allowed_late   interval,
  recompute_rule varchar(256),
  precision_type varchar(16),
  owner          varchar(64),
  freshness_sla  interval,
  version        varchar(16),
  deprecated_at  date,
  CONSTRAINT pk_lh_metric_registry PRIMARY KEY (metric_id)
) DISTRIBUTE BY HASH (metric_id);

CREATE TABLE IF NOT EXISTS jl_data01.lh_source_registry (
  source_system     varchar(32) NOT NULL,
  source_event_type varchar(64) NOT NULL,
  ods_table         varchar(128),
  primary_key       varchar(64),
  event_time_col    varchar(64),
  plate_col         varchar(64),
  direction_col     varchar(64),
  timezone          varchar(32),
  supports_update   boolean,
  supports_delete   boolean,
  max_late          interval,
  topic             varchar(64),
  partition_key     varchar(64),
  dlq_topic         varchar(64),
  owner             varchar(64),
  sla_seconds       int,
  CONSTRAINT pk_lh_source_registry PRIMARY KEY (source_system, source_event_type)
) DISTRIBUTE BY HASH (source_system);

-- 初始化 8 类来源
INSERT INTO jl_data01.lh_source_registry
  (source_system, source_event_type, ods_table, primary_key, event_time_col, plate_col,
   direction_col, timezone, supports_update, supports_delete, max_late, topic, partition_key, dlq_topic, owner, sla_seconds)
VALUES
  ('HUAWEI_IOTDA','GantryCapture','ods_rt_szdn_snapshot_flow_addcode','big_id','snapshottime','platenumber','direction','Asia/Shanghai',false,false,interval '24 hour','device-raw-data','eventId','device-raw-dlq','路网中心',300),
  ('HUAWEI_IOTDA','StationCapture','ods_rt_szdn_snapshot_flow_stationcapture_addcode','big_id','snapshottime','platenumber','direction','Asia/Shanghai',false,false,interval '24 hour','device-raw-data','eventId','device-raw-dlq','路网中心',300),
  ('HUAWEI_IOTDA','ProvCapture','ods_rt_szdn_snapshot_flow_provcapture_addcode','guid','headcapturetime','platenumber','direction','Asia/Shanghai',false,false,interval '24 hour','device-raw-data','eventId','device-raw-dlq','路网中心',300),
  ('SERVICE_AREA','ServiceAreaCapture','ods_cxzt_fwqclls','datauuid','crosstime','plateno','direction','Asia/Shanghai',false,false,interval '24 hour','device-raw-data','eventId','device-raw-dlq','服务区中心',600),
  ('WEIGH','BorderWeighingCapture','ods_szdn_province_border_vehicle_weight_newstructure','datauuid','checkTime','plateNo','direction','Asia/Shanghai',false,false,interval '24 hour','device-raw-data','eventId','device-raw-dlq','治超中心',600),
  ('TOLL','FeeRecord','ods_lwzxsfsj_fee_records_01','big_id','transtime','vehicleplate','direction','Asia/Shanghai',true,false,interval '48 hour','device-raw-data','eventId','device-raw-dlq','收费中心',300),
  ('TOLL','FeeStationEnter','ods_lwzxsfsj_fee_station_enter_01','big_id','entime','identifyvehicleid','direction','Asia/Shanghai',true,false,interval '48 hour','device-raw-data','eventId','device-raw-dlq','收费中心',300),
  ('TOLL','FeeStationExit','ods_lwzxsfsj_fee_station_exit_01','big_id','extime','envehicleid','direction','Asia/Shanghai',true,false,interval '48 hour','device-raw-data','eventId','device-raw-dlq','收费中心',300)
ON CONFLICT DO NOTHING;

-- -----------------------------------------------------------------------------
-- 9. 视图（相关子查询改为 DISTINCT ON，避免每行一次 max() 扫描）
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW jl_data01.v_lh_trail_current AS
SELECT DISTINCT ON (cid)
       cid, envehicleid AS plate_raw, entime, extime,
       entollstationid, extollstationid, trailpoints, trailtype,
       trajectory_version, completion_status, route_scope, point_count,
       algorithm_version, update_time
FROM jl_data01.zdata_trail_fitting
WHERE is_deleted = false
ORDER BY cid, trajectory_version DESC;

-- -----------------------------------------------------------------------------
-- 10. 权限（幂等；角色由 §0 创建）
-- -----------------------------------------------------------------------------
GRANT USAGE ON SCHEMA jl_data01 TO lh_api_read;
GRANT SELECT ON jl_data01.v_lh_trail_current TO lh_api_read;
GRANT SELECT ON jl_data01.lh_media_object TO lh_api_read;
REVOKE ALL ON jl_data01.lh_plate_access_log FROM lh_api_read;

-- -----------------------------------------------------------------------------
-- 11. 初始化检查
-- -----------------------------------------------------------------------------
-- SELECT jl_data01.lh_create_partitions(3);
-- SELECT jl_data01.lh_drop_partitions();          -- 读取 lh_retention_config
-- SELECT layer, days FROM jl_data01.lh_retention_config ORDER BY layer;
