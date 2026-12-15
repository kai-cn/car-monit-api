# 2026-12-16 表结构字段设计优化证据（30 号文档）

脚本：`car-monit-lakehouse/scripts/pg18-schema-opt.sh`

| 用例 | 行数 | 索引 | 说明 |
|---|---:|---|---|
| `legacy-pk` / `compact-pk` | 100,000,000 | 仅主键 | 主对比：字段类型 + 列序，唯一自变量 |
| `legacy-4` / `compact-4` | 25,000,000 | 主键 + 3 棵二级索引 | 全索引对照：含 Q1/Q2/Q3 |

文件命名：`<阶段>-<行数>-<schema>-<index_mode>.<csv|log|txt>`

- `gen-*.csv`：造数耗时、binary 文件字节数
- `prewarm-*.csv`：无索引预热灌数（供建索引，不计写入吞吐）
- `index-*.csv`：索引名与字节数
- `bench-*.csv`：带索引 COPY 计时、heap/idx/total 字节、B/行、WAL 字节
- `queries-*.csv`：Q1 单日聚合 / Q2 7 天去重计数 / Q3 点查，每项 2 趟
- `explain-*.txt`：`EXPLAIN (ANALYZE, BUFFERS)`
- `bench-*.log`：完整日志（PG 版本、GUC、每步输出）

已知缺口：`explain-100000000-legacy-pk.txt` 采集时表已被后续 25M 用例 DROP，
文件内为 `relation does not exist`；100M 点查耗时见 `queries-100000000-legacy-pk.csv`。
