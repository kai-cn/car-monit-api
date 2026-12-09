-- 流模式：快照 + binlog 追增，print sink 打日志，按 +I[ 行数断言
SET 'execution.runtime-mode' = 'streaming';
SET 'parallelism.default' = '1';
SET 'execution.checkpointing.interval' = '5s';
SET 'pipeline.name' = 'cdc-verify-stream-print';

CREATE TABLE mysql_src (
  id           BIGINT,
  plate_no     STRING,
  trail_type   INT,
  collect_time TIMESTAMP(3),
  PRIMARY KEY (id) NOT ENFORCED
) WITH (
  'connector'     = 'mysql-cdc',
  'hostname'      = 'cmt-mysql',
  'port'          = '3306',
  'username'      = 'root',
  'password'      = 'root',
  'database-name' = 'cdcbench',
  'table-name'    = 't_trail'
);

CREATE TABLE print_sink (
  id           BIGINT,
  plate_no     STRING,
  trail_type   INT,
  collect_time TIMESTAMP(3)
) WITH ('connector' = 'print');

INSERT INTO print_sink SELECT id, plate_no, trail_type, collect_time FROM mysql_src;
