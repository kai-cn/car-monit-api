# 证据：gauss7 远端合并收尾（2026-12-09 下午）

> 本轮是收尾/合并轮：把本地 PG19 造数优化与 FREEZE 并行化负结果落成提交，
> 并把远端并行推送的 openGauss 7（gauss7）五提交合并进同一分支后推送。
> 本目录记录**合并这一动作本身**的可复核证据；性能数据见
> `../20261209-pg19-bulk/`、`../20261209-pg19-freeze/`。

## 1. 文件清单

| 文件 | 内容 |
|---|---|
| `git-validation.txt` | 合并后 git 快照：提交图、双父节点、ahead/behind、双方能力符号与脚本共存检查 |
| `merge-test.log` | 合并后全量测试完整输出（`mvn -o -pl flink-trail-common,flink-trail-simulator -am test`），112 + 7 用例全绿、BUILD SUCCESS |

## 2. 合并经过（如实记录）

分叉点 `e1920602`，双方 `1 vs 5`：

- **本地两提交**：`30956236`（PG19 COPY BINARY 优化）、`87115c5e`（FREEZE 并行流水线实现并证伪）
- **远端五提交**：`bd0c4ec0` → `a538c084` → `7ae77e4f` → `33ccc8a0` → `1429a7f9`（openGauss 7 造数兼容、分区键探测、装载日志归档、基准口径复核、benchmark 复测）

操作：

1. 提交前验证工作区改动：common 112 + simulator 7 全绿；
2. `git add -A && git commit` → `87115c5e`，工作区转干净；
3. `git merge --no-ff origin/iot-flink-deepseek` → `685e7854`，**自动合并、零文本冲突、无需手工解冲突**；
4. 合并后语义核验 + 全量测试（见 `merge-test.log`）；
5. `git push` → `1429a7f9..685e7854` 快进更新远端；token 经命令行临时提供，未写入任何仓库文件。

## 3. 零冲突的原因（改动行区不重叠）

| 文件 | 本地改动区 | 远端 gauss7 改动区 |
|---|---|---|
| `TableSchema.java` | 45-92 / 354-383 / 514-577 行（binary/freeze 支持） | 389-437 行（openGauss 分区键探测、`queryHotFloor`） |
| `BulkDataGenerator.java` | 162-164 / 247-330 / 440-565 / 842-1101 行（freeze 流水线、通道抽象） | 698-723 行（`tuneForBulkLoad` GUC 探测、`lockwait_timeout`） |
| 文档 | `21` 新增 | `06`/`09`/`19`/`20` |

`tuneForBulkLoad` 是唯一双方靠近的方法：本地只在其外部新增流水线调用，远端只改方法体内部，
文本不重叠。合并后确认两边语义都保留（`git-validation.txt` 的符号检查段）。

## 4. 合并后能力矩阵（两条线共存）

- **PG19 侧**：`--copy-format=binary`、`--freeze`、`--freeze-pipeline`（默认关）、
  `PipelinedCopyTarget`、`attachBlockSink`；
- **openGauss 侧**：`pg_partition` 分区键探测、`hasPartitionedTable` 缓存、
  `lockwait_timeout` 兼容、`cstore_backwrite_*`、`supportedGucs`；
- **脚本/配置**：双方脚本全部共存（`pg19-*.sh`、`parity-bench.sh`、`opengauss/*.sh`、
  `docker-compose.og.yml`、`deploy/sql/og/`）。

合成本身**不改变任何运行时行为**，只让两份并行改动在同一分支共存。

## 5. 合并后验证结论

```
common   Tests run: 112, Failures: 0, Errors: 0, Skipped: 0
simulator Tests run: 7,  Failures: 0, Errors: 0, Skipped: 0
BUILD SUCCESS
```

推送后：`git status -sb` = `## iot-flink-deepseek...origin/iot-flink-deepseek`（无 ahead/behind）。
