# 2026-12-09 同口径基准复核（PG16 列存 vs openGauss 列存）

## 为什么要做这一轮

`20`/`09`/`06` 早期版本写的「openGauss 比 PG 快 2.26×、体积 0.14×」经证据回查不成立：

| 早期说法 | 实际情况 |
|---|---|
| PostgreSQL 15 + Citus columnar | 93,826 行/s 与 191 GB 出自 **PG 15.20 + heap 行存**轮（`13`/`14`，有 `select version()`）；citus columnar 是下一轮 **PG 16.15** 才引入（`18`/`19`/`EV-01`） |
| 93,826 行/s 是列存吞吐 | 是 **heap + 16 线程 + 含索引重建 20m32s + ANALYZE 234s**（`2026-12-07-perf/gen.log:409`） |
| 191 GB 是 2.7 亿行体积 | 是 **2.54 亿行 heap 数据集的 pgdata 卷**（`08 §5.1`） |
| PG16 列存 2.7 亿 = 308,763 行/s / 39 GB | **无原始日志**（`19 §5` 孤证），不可复验 |

两个轮次被拼成一张表，且左列行存、右列列存，相除没有意义。

## 本轮做了什么

`scripts/parity-bench.sh`：同一个 jar、同一份 `--table-rows`、同一线程数（3）、
同一 CPU 亲和（`taskset -c 0-3`），每种存储**各自重建表**，只改引擎与存储方式。

- 环境：`environment.txt`（PG 16.16 + citus 12.1 / citus_columnar 11.3；openGauss 7.0.0 build 2397a86f）
- 原始 CSV：`parity-m*.csv`（440 万行 × 9 组）、`parity-s*.csv`（2700 万行 × 3 组）
- 原始日志：`logs/`（27 份，含 jar 自报的「数据写入完成」行）
- 汇总：`summary.txt`

## 结论

| 对比（中位数） | 440 万行 | 2700 万行 |
|---|---:|---:|
| PG16 列存 zstd ÷ openGauss 列存 HIGH | **1.77×（PG 更快）** | **2.10×（PG 更快）** |
| PG16 列存 zstd ÷ openGauss 列存 LOW | 1.31× | 1.56× |
| PG 行存 ÷ openGauss 行存 | 3.16× | 未测 |
| openGauss LOW ÷ HIGH | 1.35× | 1.35× |

- **openGauss 比 PG 快 2.26× 是错误归因**，方向也反了：同等条件下 PG 列存快 1.8~2.1 倍。
- openGauss 列存 HIGH 的优势在体积：48.2 B/行，比 PG zstd 的 56.8 B/行小 **15%**；
  代价是吞吐只有 PG 的 1/1.8。LOW 档吞吐翻倍、体积也翻倍到 100 B/行。
- 两条曲线都随规模上扬（PG 242k→322k，OG HIGH 137k→153k），规模越大 PG 优势越大。
- 本轮机器为 32 核 / 123 GiB（JVM 限 4 核），与归档轮次的 4 核 / 8 GiB cgroup 不同规格，
  **绝对数字不可跨轮比较**，只用于同一台机器上的相对比较。

## 复现

```bash
cd car-monit-flink
./scripts/parity-bench.sh --engine pg --storage columnar --compression zstd --reps 3 --label m1
./scripts/parity-bench.sh --engine og --storage columnar --compression HIGH --reps 3 --label m3
```

---

## 复测可复现性验证（2026-12-09 12:52~13:05）

为验证结果可复现，重启 PG16 / openGauss 后按**完全相同参数**重跑了重叠配置
（原始 CSV：`parity-rr*.csv`，日志：`logs/rr*.log`，逐组对比：`rerun.txt`）。
环境一致性：PG 16.16 + citus 12.1、openGauss 7.0.0 build 2397a86f、jar md5
`26f25d0a8954eb6595caed717fe22680`（与首测同一份），两边 `synchronous_commit` 与首测主组一致。

| 组 | 首测中位 | 复测中位 | 偏差 |
|---|---:|---:|---:|
| 440 万 PG 列存 zstd | 241,758 | 241,758 | 0.0% |
| 440 万 OG 列存 HIGH | 136,648 | 139,241 | +1.9% |
| 440 万 OG 列存 LOW | 184,874 | 192,982 | +4.4% |
| 2700 万 PG 列存 zstd | 321,736 | 306,106 | −4.9% |
| 2700 万 OG 列存 HIGH | 153,020 | 152,758 | −0.2% |

复测比值：440 万 PG÷OG(HIGH) = **1.74×**、2700 万 = **2.00×**，
与首测的 1.77× / 2.10× 方向和量级一致。**结论可复现**：PG 列存比 openGauss 列存快 1.7~2.1 倍。
