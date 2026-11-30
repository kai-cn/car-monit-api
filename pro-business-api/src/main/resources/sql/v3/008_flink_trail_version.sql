-- =====================================================================
-- Flink 轨迹版本表（jl_data01.zdata_trail_fitting_version）
--
-- 用途：
--   1. 不可变版本链，解决“补点生成新 UUID”与“同 UUID 多版本”的语义冲突；
--   2. 轨迹补算/回放/对账的事实来源；
--   3. 现有 zdata_trail_fitting 继续作为 latest 表供 API 查询。
--
-- 说明：
--   - 不在本脚本中修改现有 zdata_trail_fitting，避免破坏线上查询；
--   - 若生产 DBA 已禁止自动建表，请关闭 trail.job.gauss.auto-create。
-- =====================================================================

CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version (
    trajectory_id          varchar(64)  NOT NULL,
    version_uuid           varchar(64)  NOT NULL,
    version_no             bigint       NOT NULL,
    supersedes_version_uuid varchar(64),
    plate_key              varchar(255) NOT NULL,
    trail_type             smallint     NOT NULL,
    point_count            integer      NOT NULL,
    enter_time             timestamp(6),
    exit_time              timestamp(6),
    trail_points           text[]       NOT NULL,
    version_reason         varchar(32)  NOT NULL,
    source_watermark       timestamp(6),
    job_version            varchar(64),
    dictionary_version     bigint,
    created_at             timestamp(6) NOT NULL DEFAULT now(),
    CONSTRAINT pk_zdata_trail_fitting_version PRIMARY KEY (trajectory_id, version_no)
);

COMMENT ON TABLE  jl_data01.zdata_trail_fitting_version IS '车辆轨迹不可变版本表（Flink 轨迹作业写入）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.trajectory_id IS '稳定轨迹 ID（同一次行程不变）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.version_uuid IS '版本唯一 UUID（补点/迟到/修正生成新版本）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.version_no IS '同 trajectory_id 内单调递增版本号';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.supersedes_version_uuid IS '直接前驱版本 UUID';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.plate_key IS '规范化车牌聚合键';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.trail_type IS '0=不完整，1=完整';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.point_count IS '轨迹点数量';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.enter_time IS '轨迹起时间（业务时间）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.exit_time IS '轨迹止时间（业务时间）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.trail_points IS '轨迹点 JSON 字符串数组（每个元素一个点）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.version_reason IS 'INITIAL/APPEND/LATE_EVENT/CORRECTION/GAP_CLOSE/IDLE_CLOSE/FLUSH';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.created_at IS '版本发布时间';

-- 落库 DLQ：单条轨迹版本写入失败（分区缺失/超长/约束冲突）时保存，避免整批回滚导致作业无限重启
CREATE TABLE IF NOT EXISTS jl_data01.flink_trail_sink_dlq (
    id            bigserial     PRIMARY KEY,
    version_uuid  varchar(64),
    trajectory_id varchar(64),
    version_no    bigint,
    payload       text,
    error_message varchar(2000),
    created_at    timestamp(6) NOT NULL DEFAULT now()
);

COMMENT ON TABLE jl_data01.flink_trail_sink_dlq IS 'Flink 轨迹落库死信（按版本保存，可人工重放）';

-- openGauss 3.0 不支持 CREATE INDEX IF NOT EXISTS，用 pg_class 判断后动态建索引
DO $$
BEGIN
    -- 版本 UUID 全局唯一：同一版本 checkpoint 重放不会产生重复行
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01'
                     AND c.relname = 'uk_zdata_trail_fitting_version_uuid'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE UNIQUE INDEX uk_zdata_trail_fitting_version_uuid
                 ON jl_data01.zdata_trail_fitting_version (version_uuid)';
    END IF;

    -- 历史列表/对账按出口时间查询
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01'
                     AND c.relname = 'idx_zdata_trail_fitting_version_extime'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE INDEX idx_zdata_trail_fitting_version_extime
                 ON jl_data01.zdata_trail_fitting_version (exit_time)';
    END IF;

    -- 按车牌查历史版本
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01'
                     AND c.relname = 'idx_zdata_trail_fitting_version_plate'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE INDEX idx_zdata_trail_fitting_version_plate
                 ON jl_data01.zdata_trail_fitting_version (plate_key)';
    END IF;
END $$;
