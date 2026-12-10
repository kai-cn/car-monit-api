-- CDC 全链路：MySQL 8.4 --binlog--> Flink 2.2.1 (mysql-cdc 3.7.0-2.2) --jdbc--> PG19
-- 目的：测「快照阶段」与「binlog 追增阶段」的端到端行/s，证明 CDC 不只是能读，还能写。
SET 'execution.runtime-mode' = 'streaming';
SET 'parallelism.default' = '2';
SET 'execution.checkpointing.interval' = '10s';
SET 'pipeline.name' = 'cdc-pg-bridge';

CREATE TABLE mysql_src (
  id           BIGINT,
  plate_no     STRING,
  trail_type   INT,
  lng          DECIMAL(10, 6),
  lat          DECIMAL(10, 6),
  collect_time TIMESTAMP(3),
  payload      STRING,
  PRIMARY KEY (id) NOT ENFORCED
) WITH (
  'connector'     = 'mysql-cdc',
  'hostname'      = 'cmt-mysql',
  'port'          = '3306',
  'username'      = 'root',
  'password'      = 'root',
  'database-name' = 'cdcbench',
  'table-name'    = 't_trail',
  'server-id'     = '5401-5404',
  'scan.incremental.snapshot.chunk.size' = '8096'
);

CREATE TABLE pg_sink (
  id           BIGINT,
  plate_no     STRING,
  trail_type   INT,
  lng          DECIMAL(10, 6),
  lat          DECIMAL(10, 6),
  collect_time TIMESTAMP(3),
  payload      STRING,
  PRIMARY KEY (id) NOT ENFORCED
) WITH (
  'connector'                  = 'jdbc',
  'url'                        = 'jdbc:postgresql://pg19:5432/routechk2',
  'table-name'                 = 'cdcbench.t_trail',
  'username'                   = 'gaussdb',
  'password'                   = 'gaussdb',
  'sink.buffer-flush.max-rows' = '10000',
  'sink.buffer-flush.interval' = '200ms',
  'sink.max-retries'           = '3'
);

INSERT INTO pg_sink SELECT id, plate_no, trail_type, lng, lat, collect_time, payload FROM mysql_src;
