-- ============================================================================
-- 文件：scripts/fix-trailtype.sql
-- 用途：把 zdata_trail_fitting.trailtype 按「跨省全程 / 路段」口径重算一遍。
--
-- 背景：批量造数器在早期版本里把 trailtype 硬编码为 1，导致千万级数据集里
--       「跨省全程屏蔽」（trailtype = 0）的查询永远返回空。生成器已修正，本脚本
--       用于修复已生成的历史数据，保证压测数字真实。
--
-- 口径（与 TrailTypePolicy.CROSS_PROVINCE 完全一致，home_province = 36）：
--   1 = 出入口站都齐全、时间有序、两端都不在门架、两端省码都是 36（路段行程）
--   0 = 其余全部（跨省全程 / 门架端点 / 出入口缺失 / 时间倒挂）
--
-- 省码位置：站点编码 1 位类型 + 4 位路线号 + 2 位省码 + 3 位机构 + 4 位序号，
--           即 substr(code, 6, 2)。注意 G0044360150030 的省码是 36（0044 是路线号）。
--
-- 用法：
--   psql -h <host> -U gaussdb -d ruoyi -f scripts/fix-trailtype.sql
--   跑完必须 ANALYZE，否则查询计划会因统计信息过期而偏离。
--
-- 说明：trailtype 没有索引，UPDATE 走 HOT 路径，不会引起索引膨胀；
--       但会重写约 20~25% 的元组，建议在业务低峰或造数刚结束时执行。
-- ============================================================================

\timing on

BEGIN;

-- 1) 先看修复前的分布，留作对比
SELECT 'before' AS stage, trailtype, count(*) AS rows
FROM jl_data01.zdata_trail_fitting
GROUP BY trailtype
ORDER BY trailtype;

-- 2) 重算：只更新与目标值不一致的行（幂等，可重复执行）
UPDATE jl_data01.zdata_trail_fitting t
SET trailtype = 0
WHERE t.trailtype <> 0
  AND (
        t.entime IS NULL
     OR t.extime IS NULL
     OR t.extime < t.entime
     OR coalesce(t.entollstationid, '') = ''
     OR coalesce(t.extollstationid, '') = ''
     OR coalesce(t.entollstationname, '') LIKE '%门架%'
     OR coalesce(t.extollstationname, '') LIKE '%门架%'
     OR substr(t.entollstationid, 6, 2) <> '36'
     OR substr(t.extollstationid, 6, 2) <> '36'
  );

-- 3) 反向补齐：理论上不会有（生成器只写 0/1），但保证脚本对任意初始状态都收敛
UPDATE jl_data01.zdata_trail_fitting t
SET trailtype = 1
WHERE t.trailtype <> 1
  AND t.entime IS NOT NULL
  AND t.extime IS NOT NULL
  AND t.extime >= t.entime
  AND coalesce(t.entollstationid, '') <> ''
  AND coalesce(t.extollstationid, '') <> ''
  AND coalesce(t.entollstationname, '') NOT LIKE '%门架%'
  AND coalesce(t.extollstationname, '') NOT LIKE '%门架%'
  AND substr(t.entollstationid, 6, 2) = '36'
  AND substr(t.extollstationid, 6, 2) = '36';

COMMIT;

-- 4) 修复后分布 + 交叉校验（跨省行数应与「省码不等于 36」的行数吻合）
SELECT 'after' AS stage, trailtype, count(*) AS rows
FROM jl_data01.zdata_trail_fitting
GROUP BY trailtype
ORDER BY trailtype;

SELECT count(*) AS cross_province_rows,
       count(*) FILTER (WHERE t.trailtype = 0) AS marked_zero
FROM jl_data01.zdata_trail_fitting t
WHERE substr(coalesce(t.entollstationid, 'x'), 6, 2) <> '36'
   OR substr(coalesce(t.extollstationid, 'x'), 6, 2) <> '36';

ANALYZE jl_data01.zdata_trail_fitting;
