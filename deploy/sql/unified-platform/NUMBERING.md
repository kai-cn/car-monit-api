# 迁移编号规则（并行开发必读）

> **本目录的 SQL 文件不由人写，由 `tools/unified-platform/gen_migrations.py` 生成。**
> 手写一个 `V2__xxx.sql` 会同时踩两个坑，见下。

## 1. 为什么不能手写

| 坑 | 现象 | 根因 |
|---|---|---|
| **MANIFEST 漂移** | `gen_migrations.py --check` 报 `DRIFT`，CI 红 | 生成器按 `appendix/E-核心DDL.sql` 重算全部文件与 sha256；多出来的手写文件不在清单里，改过的生成文件哈希对不上 |
| **表集合不一致** | `spec_lint.py` 报 `C12 迁移集存在附录 E 未定义的表` | C12 断言「迁移集表集合 == 附录 E 表集合」，手写表必然多出来 |
| **被下次生成覆盖** | 手写内容悄无声息消失 | 生成器 `write_text` 直接覆盖同名文件 |

三个坑里最危险的是第三个：本地跑通了、提交了、CI 也过了（如果只跑了 `--check` 而没重新生成），
下次谁跑一次 `gen_migrations.py` 就把它冲掉，而且 diff 上看不出来是谁弄丢的。

## 2. 加一张表的正确姿势

```bash
# 1) 在附录 E 里新增一节（编号从 11 起，见 §3）
vim docs/unified-platform/appendix/E-核心DDL.sql

# 2) 在生成器的 SECTION_MAP 里登记：节号 -> (引擎, 文件名)
vim tools/unified-platform/gen_migrations.py

# 3) 重新生成（不要手写产物）
python3 tools/unified-platform/gen_migrations.py

# 4) 提交「附录 E + 生成器 + 产物」三件套，缺一 CI 红
python3 tools/unified-platform/gen_migrations.py --check
python3 tools/unified-platform/spec_lint.py
```

## 3. 编号段划分

### 3.1 附录 E 的章节号

| 段 | 用途 | 状态 |
|---|---|---|
| 1–10 | 现有 11 张表（Bronze / 审计 / 起点 / 缺口 / 修订 / 选主 / 导出 / 媒体 / Silver / Gold） | **冻结**，只允许改内容不允许改编号 |
| 11–19 | 控制面新增表（`ctl.*`） | 可用 |
| 20–29 | 湖仓新增表（`lake.*`） | 可用 |
| 30+ | 预留 | 需 ADR |

### 3.2 迁移文件名

| 文件 | 引擎 | 状态 | 谁可以加 |
|---|---|---|---|
| `ctl/V1__baseline.sql` | PostgreSQL / openGauss | **冻结** | 无人（只能由 E 的 2–8 节重新生成） |
| `ctl/V2__*.sql` 起 | 同上 | 可用 | A-数据，一次只加一个 |
| `lake/V1__bronze.sql` | Iceberg | **冻结** | 无人 |
| `lake/V2__silver.sql` | Iceberg | **冻结** | 无人 |
| `lake/V3__gold.sql` | Iceberg | **冻结** | 无人 |
| `lake/V4__*.sql` 起 | Iceberg | 可用 | A-数据，一次只加一个 |

**为什么 `ctl/V1` 和 `lake/V1–V3` 冻结**：它们已经进过环境，改内容等于改历史。
新增表一律开新文件，靠 `SECTION_MAP` 把新章节路由到新文件名。

## 4. 并行开发下的串行点

`gen_migrations.py` 里的 `SECTION_MAP` 是一个**单点字典**。8 个 agent 同时改它必然冲突。

规则：

1. **只有 A-数据 可以改 `SECTION_MAP` 和跑生成器**
2. 其他任务需要新表时，在 PR 描述里写清「表名 / 引擎 / 章节号 / 字段清单」，由 A-数据统一落
3. 同一时刻只允许一个未合并的迁移 PR——迁移是全局有序的，不能并行

## 5. 现有表清单（生成结果，勿手改）

| 引擎 | 文件 | 表 |
|---|---|---|
| ctl | `V1__baseline.sql` | `ctl.ingest_audit`、`ctl.bronze_start_at`、`ctl.pre_bronze_gap`、`ctl.trail_revision`、`ctl.leader_epoch`、`ctl.export_task`、`ctl.image_catalog`、`ctl.image_deletion_audit` |
| lake | `V1__bronze.sql` | `lake.bronze.bronze_raw_event` |
| lake | `V2__silver.sql` | `lake.silver.dwd_vehicle_trajectory` |
| lake | `V3__gold.sql` | `lake.gold.dws_gantry_traffic_5m` |

> 注：`ctl.leader_epoch` 已存在于基线（附录 E §6），**T-04 不需要新建表**，
> 只需要在应用侧接上 `epoch` 校验。此前任务清单里写的
> `V2__leader_epoch.sql` 是错的，已在本文件更正。
