# 2026-12-21 表结构迁移 opt2 评估基准证据（36 号文档）

> @author Tencent Hunyuan Hy
> @date 2026-12-21 16:48:01
> @description: 36 号评估文档《36-表结构迁移工作量评估与落地方案.md》的基准数据解析脚本与原始输出归档；
>   直接解析 `docs/jl_data01-26-11-30.sql` 与 opt2 DDL，产出表/列/行数、非空列、约束索引、字典来源、
>   字典匹配率、数据质量/类型问题、轨迹点统计等全部实测依据。
> @usage: `python analyze_baseline.py`（仅标准库，无需数据库/服务）；输出覆盖本目录的
>   `metrics.json`、`*.csv`、`analyze_baseline.out.txt`。
> @dependencies: Python 3.8+（本次复算使用 Python 3.15.2，仅标准库）；
>   输入 `docs/jl_data01-26-11-30.sql`、`car-monit-flink/deploy/sql/opt2/01-flow-tables.sql`、
>   `02-trail-tables.sql`（本证据对应 36 号文档的 v1 评估快照，脚本只读不修改输入）。

## 输入快照与校验和

| 文件 | 字节数 | SHA256 |
|---|---:|---|
| `docs/jl_data01-26-11-30.sql` | 28,955,757 | `F7B9DEF78D44D2D9E5360F3112D3B579E5B1904230C8C23BED480335BC7B04E3` |
| `car-monit-flink/deploy/sql/opt2/01-flow-tables.sql` | — | `F535D0CB8227C80CBD11104C67FACB96AA154F8E38C2034D3F3FD05AC3F8F9F2` |
| `car-monit-flink/deploy/sql/opt2/02-trail-tables.sql` | — | `8075EB4C7DDCE5F4399C72D2479DF05B8FE0D7CBA6C583F6852B9A278C537FC4` |

- 基准 dump 来源：WSL gauss3.0 5432（PostgreSQL 9.2.4 语法）Navicat 导出，`RuoYi` 库 schema `jl_data01`，导出时间见文件头 2026-11-30 20:45:18。
- 复算日期：2026-12-21 16:48:01（Asia/Shanghai）。

## 文件说明

| 文件 | 说明 |
|---|---|
| `analyze_baseline.py` | 单文件复算脚本（`re/json/csv/argparse/pathlib/collections` 标准库）；解析 dump 的 `CREATE TABLE`、`INSERT ... VALUES (...)`、`ALTER TABLE`、`CREATE INDEX` 与 opt2 DDL 列数，输出下列全部文件 |
| `analyze_baseline.out.txt` | 脚本完整文本输出（人读版证据） |
| `metrics.json` | 结构化指标（overview、target_tables、dict_sources、location_dict_types、dictionary_match_rates、data_quality_findings、table_names） |
| `target-table-stats.csv` | 10 张目标表 + 缺失 archive 的行数、dump 数据 MB、旧列/opt2 列、非空/全空列、约束/索引数量 |
| `dictionary-source-stats.csv` | 8 张字典来源表的行数与关键列 distinct |
| `dictionary-match-rates.csv` | 全部字典匹配检查的 matched/total/百分比（含 14 位站点前缀检查） |
| `data-quality-findings.csv` | 全部格式/类型/键/枚举实测发现（表、列、问题、bad/total、样例、附加统计） |

## 口径

- **行数**：每条 `INSERT INTO "jl_data01"."<表>" VALUES (...)` 为一行一条记录，按 SQL 单引号字符串状态机解析（`''` 还原为 `'`，`NULL` 判空）；`insert_statements=parsed_rows=20,344`。
- **列**：仅统计 `CREATE TABLE ... (...)` 块内列定义行，不计 `CONSTRAINT/PRIMARY KEY/UNIQUE`；opt2 列数从 `opt2/01-flow-tables.sql`、`02-trail-tables.sql` 的 `CREATE TABLE IF NOT EXISTS` 块解析。
- **非空列**：该列在任意一行值非 `NULL`；**全空列**：所有行均为 `NULL`。
- **数据 MB**：对应表 INSERT 行 UTF-8 字节数 ÷ 1,048,576（dump 文本体积，非数据库磁盘体积）。
- **字典匹配率**：去引号后精确比较（区分大小写），空值不计入分母；14 位前缀检查为 `值[:14]` 是否在 gantry/toll/service 码的 14 位前缀集合中。
- **dirty/format 判定**：数字 `-?\d+`；UUID `8-4-4-4-12` 十六进制；hex32 `[0-9a-fA-F]{32}`；金额 `-?\d+(\.\d{1,2})?`（loadRate 直接尝试 `float()` 以覆盖 `.0744` 省略前导 0 的写法）。
- **索引**：Navicat dump 的 `CREATE INDEX` 跨多行，按首行 `CREATE [UNIQUE] INDEX "<name>" ON "jl_data01"."<表>" ...` 计数（共 7 条）；`ALTER TABLE ... ADD CONSTRAINT` 共 29 条。
- **分区**：`CREATE TABLE ... PARTITION BY` 实际为 0；全文 `PARTITION BY` 出现 3 次，均在 `v3_*` 函数文本中。
- **轨迹点**：解析 `zdata_trail_fitting.trailpoints` 文本数组中的 `captureTime` 出现次数作为点数（共 11,139）；`locationId` 用双反斜杠转义正则提取（共 11,129 次引用、953 个 distinct，其中 11,120 次命中字典码集合）。

## 核心结果摘要

- 总览：56 张表、1,165 列、20,344 条 INSERT、18 sequence、8 函数、0 视图、7 个 `CREATE INDEX`、29 条约束、0 张分区表；`ods_raw_event_archive` 缺失。
- 目标 10 表：6,890 行、480 旧列 → 242 opt2 列（-49.6%）、433 非空列、47 全空列；`ods_raw_event_archive` 在基准中无表（opt2 为 13 列）。
- 字典来源 8 表合计 5,610 行：`ods_szdn_gantry` 1,526、`gantry_ip` 1,033、`section` 85、`toll` 321、`toll_station_ip` 302、`service` 218、`org` 481、`zdata_location_dict` 1,644（gantry 1,053 / toll 336 / service 255）。
- 匹配缺口（关键）：`station.orgcode → org_code` 0/792；`fee.entollstationhex → toll.hex_code/loc_all` 0/1,016；`enter/exit` 站码 exact 8%/2%、14 位前缀 18%/4%；`trail` 站码 exact 50%/13%；`prov.gantryid` 3/356；`weight.siteId` 0/300；轨迹点 `locationId` 11,120/11,129（99.9%）。
- 类型/脏数据（关键）：`addcode.big_id` 36/936 为 32hex；`prov.guid` 356/356 非 UUID（`时间戳_32hex`）；`cxzt.datauuid` 3/3 为 `uuid-fwq-*`；`trail.cid` 641 条 hex32 + 41 条带连字符 UUID；`outbox.event_id` 2,159/2,159 为 hex32 且 distinct=2,159；`fee.vehicleplate` 1,016/1,016 带 `_颜色` 后缀；`enter.terminalno/terminaltransno` 174/317、156/317 非整型；`exit` 40/270、31/270；`fee.rateversion` 1,016/1,016 非整型（4 个含竖线值）；`weight.vehicleColorCode='Z'`、`vehicleTypeCode='X99'`、`dataType='weigh'`、`dataSource='ZdTrails:BorderWeighing'` 各 300/300 非整型；`weight.loadRate` 0–0.474193543195724（×10000 最大 4,742）；`axleArray` 300/300 可解析、最大 6 轴、单轴最大 18,207；`weight.plateNo` 200/300 为 `车牌图片未匹配`/`车牌` 脏值。

## 复算命令

```powershell
# 从仓库根执行（读取 docs/ 与 car-monit-flink/ 输入，覆盖本目录输出）
python docs/flink/evidence/20261221-opt2-migration-assessment/analyze_baseline.py

# 等价显式参数（可用于输出到临时目录做比对）
python docs/flink/evidence/20261221-opt2-migration-assessment/analyze_baseline.py `
  --sql docs/jl_data01-26-11-30.sql `
  --opt2-dir car-monit-flink/deploy/sql/opt2 `
  --out-dir docs/flink/evidence/20261221-opt2-migration-assessment
```

- 默认路径基于脚本位置推导：`REPO_ROOT = parents[4]`（本文件位于 `docs/flink/evidence/20261221-opt2-migration-assessment/`）。
- 脚本只读输入、只写 `--out-dir`；不含任何凭据或业务数据明文（仅输出聚合统计与少量样本值用于格式判定，样例中出现车牌/机构名等均来自仓库内已跟踪的基准 dump）。
- 若基准 dump 或 opt2 DDL 更新，请先更新 36 号评估文档再重新生成本目录证据，不要手工改数字。
