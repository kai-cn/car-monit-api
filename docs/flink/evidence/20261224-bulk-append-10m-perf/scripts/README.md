# 复测脚本说明（20261224-bulk-append-10m-perf）

对应报告：`docs/flink/44-bulk追加模式与千万级流水查询性能实测-20261225.md`。

## 复测基线

- 代码基线：`car-monit-api` 提交 `73577b59`（2026-12-24 代码状态，bulk 参数与表结构与本次实测一致）。
- 运行环境：PG16 `127.0.0.1:5432`（库 `traffic`，schema `jl_data01`）、API `9902`、backend `9989`、前端 `8080`。
- 若在更新的代码上复测（2026-12-30 后 ODS 主键整型化 / 去 dim / v3 已合入），表名、列名与 bulk 参数可能已变化，需按当时 schema 调整脚本中的表清单与 SQL 后再跑。

## 可覆盖的环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PERF_EV_DIR` | 本脚本目录的上一级（证据目录） | 输入 `cases.json` 与输出 json/log/截图目录；复测建议指向新目录，避免覆盖原始证据 |
| `BE_BASE_URL` / `API_BASE_URL` / `FRONT_BASE_URL` | `http://127.0.0.1:9989/9902/8080` | 三个服务地址 |
| `BE_USER` / `BE_PASS` | `admin` / `Admin@123` | backend 本地测试账号（脚本运行时登录换临时 token，不落盘） |
| `PGHOST` / `PGUSER` / `PGPASSWORD` / `PGDATABASE` | `127.0.0.1` / `postgres` / `postgres` / `traffic` | PostgreSQL 连接 |
| `TRAFFIC_INTERNAL_TOKEN` | 未设置时从运行中的 API 进程环境读取 | 机器接口 `/api/v1/internal/**` 令牌，不写入磁盘、不打印明文 |
| `SIM_JAR` | `<repo>/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar` | 模拟器可执行 jar |
| `BULK_ROWS` | `10000000` | 千万装载行数（snapshot 与 fee 各一份） |
| `CASES_DAY` | `2026-12-24` | `make_cases.py` 固定窗口用例所用日期 |

## 脚本清单与执行顺序

| 顺序 | 脚本 | 作用 | 输出 |
| --- | --- | --- | --- |
| 1 | `make_cases.py` | 采集锚点路段/门架/车牌并计算 10 组固定窗口用例的 SQL `count(*)` 真值 | `cases.json` |
| 2 | `ui_bench.py baseline` | 装载前 UI 基线（8 组用例，含首次响应/UI 稳定耗时/截图） | `ui-baseline.json`、`screenshots/baseline-*.png` |
| 3 | `run_append_probe.py` | 在独立 schema `bulk_append_probe` 验证追加/重复/`--resume`/`--freeze` 语义（不触碰 `jl_data01`，结束后自动删 schema） | `append-probe-summary.json`、`append-probe-counts.csv`、`t*.log` |
| 4 | `run_10m_bulk.py` | **向 `jl_data01` 真实追加 1000 万 snapshot + 1000 万 fee**（含前后精确行数、样本 `big_id` 留存、每 20s 资源监控） | `bulk-10m-pre.json`、`bulk-10m-result.json`、`bulk-10m.log`、`bulk-10m-monitor.jsonl` |
| 5 | `make_cases.py` | 装载后重算真值（与步骤 1 同口径） | `cases.json` |
| 6 | `run_backend_phase.py` | 经 backend 9989 调 `list`（2.5s 读超时 + 重试 1 次）、连续 10 次点击熔断爆发、32s 恢复探测 | `backend-http-bench.json` |
| 7 | `run_api_phase.py` | 经 API 9902 `/api/v1/internal/**`（300s 超时）直测 10 组用例真实耗时与 `total` 正确性 | `api-direct-bench.json` |
| 8 | `run_ui_phase.py` | 前端浏览器 10 组用例（loading 卡死、旧结果保留、toast、截图、冷却清理） | `ui-after.json`、`screenshots/after-*.png` |
| 9 | `probe_error_state.py` | 复现业务码非 200 时 toast + loading 卡死 + 旧结果保留截图 | `ui-error-state-proof.json`、`screenshots/after-error-toast-and-stuck-loading.png` |
| 10 | `collect_query_plans.py` | 采集每组用例 count/page SQL 的 `EXPLAIN (COSTS OFF)`（只读） | `plans/*.txt`、`query-plans.json` |
| 11 | `finalize_state.py` | 清理遗留慢查询、冷却 32s、健康探测确认熔断闭合、记录终态 | `final-db-state.json` |

## 运行示例

```bash
cd docs/flink/evidence/20261224-bulk-append-10m-perf
# 建议先复制一份工作目录做复测，避免覆盖原始证据
export PERF_EV_DIR=/workspace/.local/retest-bulk-append
mkdir -p "$PERF_EV_DIR"
python3 scripts/make_cases.py
python3 scripts/run_append_probe.py
python3 scripts/run_10m_bulk.py          # 会真实追加 1000 万行到 jl_data01，确认可丢弃再跑
python3 scripts/make_cases.py
python3 scripts/run_backend_phase.py     # 含 30s 熔断冷却等待，约 6~8 分钟
python3 scripts/run_api_phase.py         # 10 组用例长超时直测，约 10~15 分钟
python3 scripts/run_ui_phase.py          # 含失败用例 33s 冷却，约 5~8 分钟
python3 scripts/probe_error_state.py
python3 scripts/collect_query_plans.py
python3 scripts/finalize_state.py
```

说明：

- `ui_bench.py` 在 `after` 模式下与 `run_ui_phase.py` 功能重叠，后续实测以 `run_ui_phase.py` 为准；`ui_bench.py baseline` 仅用于装载前基线。
- 所有脚本运行期自行登录 backend 获取临时 token，或从进程环境读取内部令牌，不在仓库/证据目录写入任何明文 token。
- 若 backend 熔断器处于打开状态，任意失败用例后需等待 `openDuration=30s` 冷却；脚本已内置等待，请勿并发触发其他查询。
