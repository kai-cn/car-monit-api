-- CDC 验证用表：2000 行初始快照，随后 INSERT 验证 binlog 追增
CREATE DATABASE IF NOT EXISTS cdcbench;
USE cdcbench;

CREATE TABLE t_trail (
  id           BIGINT       NOT NULL PRIMARY KEY,
  plate_no     VARCHAR(16)  NOT NULL,
  trail_type   TINYINT      NOT NULL DEFAULT 0,
  lng          DECIMAL(10,6) NOT NULL,
  lat          DECIMAL(10,6) NOT NULL,
  collect_time DATETIME(3)  NOT NULL,
  payload      VARCHAR(128) DEFAULT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

SET SESSION cte_max_recursion_depth = 5000;
INSERT INTO t_trail (id, plate_no, trail_type, lng, lat, collect_time, payload)
WITH RECURSIVE seq AS (SELECT 1 AS n UNION ALL SELECT n + 1 FROM seq WHERE n < 2000)
SELECT n,
       CONCAT('京A', LPAD(n % 10000, 5, '0')),
       n % 4,
       116.0 + n / 100000,
       39.0 + n / 100000,
       TIMESTAMP('2026-12-01 08:00:00') + INTERVAL n SECOND,
       CONCAT('row-', n)
FROM seq;
