# bulk 追加与千万级查询性能实测证据包

对应报告：`docs/flink/44-bulk追加模式与千万级流水查询性能实测-20261225.md`。

- 实测时间：2026-12-24 23:40 ~ 2026-12-25 01:02（跨午夜，装载跨越了日期边界，报告中已按真实时钟说明影响）。
- 运行环境：本机容器沙箱（5 核 / 8.2 GiB 无 swap，PG16 `shared_buffers=128MB`、`work_mem=4MB`），API(9902)、backend(9989)、front(8080)、Flink 作业、Kafka、Redis、常驻 produce 全程在线运行。
- 测试结束后已清理测试残留的慢查询并验证 backend 熔断器恢复正常闭合（探测 `code=200`、345.5ms）。数据库中保留了本次追加的约 1000 万 snapshot 与 1000 万 fee 记录，未做删除回滚，便于后续复核查询。

## 核心文件速查

1. **追加能力受控实验**：`append-probe-summary.json`（哨兵留存、resume 语义、freeze 清表）。
2. **1000 万装载**：`bulk-10m.log`（官方吞吐日志）、`bulk-10m-result.json`（前后精确行数与净增）、`bulk-10m-monitor.jsonl`（每 20s 资源与连接监控）。
3. **查询性能结果**：
   - 前端页面：`ui-after.json`、`screenshots/`
   - backend 链路：`backend-http-bench.json`
   - API 长超时对照：`api-direct-bench.json`
   - SQL 真值与条件：`cases.json`
   - 执行计划：`plans/`、`query-plans.json`
   - 一张表汇总：`summary-table.json`
4. **复现脚本**：`scripts/`（只包含测试脚本，不含任何登录 token 或内部机器令牌；运行时由脚本本地登录获取临时 token 或从进程环境读取内部令牌）。
   - 脚本清单、环境变量与复测顺序见 `scripts/README.md`；
   - 追加受控实验脚本 `run_append_probe.py`（独立 schema，可重复执行，结束自动清理）；
   - 千万装载脚本 `run_10m_bulk.py`（真实追加 `jl_data01`，确认可丢弃再跑）；
   - 其余：`make_cases.py`、`ui_bench.py`、`run_backend_phase.py`、`run_api_phase.py`、`run_ui_phase.py`、`probe_error_state.py`、`collect_query_plans.py`、`finalize_state.py`。
   - 复测基线为 `car-monit-api` 提交 `73577b59`；在 2026-12-30 后新 schema（ODS 主键整型化/去 dim/v3）上复测需按当时表结构适配脚本。
