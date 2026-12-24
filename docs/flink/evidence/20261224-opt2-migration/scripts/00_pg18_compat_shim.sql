-- ============================================================================
-- PG18 兼容 shim：让 openGauss 3.0 / PG 9.2 导出的 jl_data01 基准 dump 可加载
-- 1) int1：openGauss 单字节整型（PG 无此类型），用 domain 映射为 smallint
-- 2) pg_systimestamp()：openGauss 内置函数（PG 无），映射为 now()
-- 用法：在 CREATE SCHEMA jl_data01 之后、执行 dump 之前运行本脚本。
-- 注意：PG 不支持 CREATE DOMAIN IF NOT EXISTS，重复执行请先 DROP DOMAIN。
-- ============================================================================
DROP DOMAIN IF EXISTS public.int1;
CREATE DOMAIN public.int1 AS smallint;
CREATE OR REPLACE FUNCTION public.pg_systimestamp() RETURNS timestamptz
LANGUAGE sql RETURN now();
