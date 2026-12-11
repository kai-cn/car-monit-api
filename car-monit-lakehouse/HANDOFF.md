# 交接文档：湖仓基座服务

> 状态：**代码与验证全部完成，已提交；远端推送因沙箱无 GitHub 凭据未完成，以交付包形式交接。**
> 精确时间与提交号以 `git log` 为准；本文记录决策、边界与复现方式。

## 1. 本次收尾做了什么

中断点是「fastjsonschema 加速契约校验」的工程收尾。本次完成：

1. **修复契约引擎回归**：`fastjsonschema.JsonSchemaValueException.path` 是 `list`，旧代码按字符串调 `.replace()`，抛 `AttributeError`，导致 4 个契约用例与 2 个 DLQ 用例变红（DLQ 错误码从 E001 掉到 E999）。新增 `_normalize_path()`，兼容 list / str / deque，统一剥离 `data` 前缀。修复后全量转绿。
2. **补 parity 门禁**：`tests/test_contract_engine_parity.py` 覆盖 golden、缺必填、来源枚举错、operation 枚举错、payload 类型错、DELETE 空 payload 合法、非空 payload 非法、全 12 来源遍历；要求 fast 与 jsonschema 判定和错误码逐例一致，否则测试红，必须把 engine 退回 `jsonschema`。
3. **依赖声明**：`pyproject.toml` 增加 `fastjsonschema>=2.21`，避免生产环境静默退化到慢路径。
4. **文档与可复现性**：新增 `README.md`、本交接文档、`scripts/verify_all.sh`，证据落 `evidence/*.txt`。

## 2. 验证矩阵

一键复现：`./scripts/verify_all.sh`（约 30 秒，全离线）。

| 项目 | 结果 | 证据 |
|---|---|---|
| 服务全量测试 | **156 passed**（原 144 + 12 parity） | `evidence/pytest.txt` |
| 规范门禁 spec_lint | PASS，0 错 / 2 跨切面指标告警 | `evidence/gates.txt` |
| 工具链测试 | 58 passed | `evidence/gates.txt` |
| 契约生成漂移 | OK，29 产物一致 | `evidence/gates.txt` |
| 吞吐基线（2 万条） | 6,996.5 条/s，写入 20,000 行，DLQ 0 | `evidence/bench.txt` |
| 本地端到端 | 建表→样本→摄取→重放去重→对账→维护计划→API 探活全通过 | `evidence/e2e.txt` |

吞吐数字来自本地 SQLite + 磁盘，是数量级与回归基线，**不是生产压测结论**。

此前已完成并保留的验证：真实 Kafka（`apache/kafka:3.9.0`，主题 `traffic.raw.v1`）E2E 跑通消费入湖、payload 解密与对账；PyIceberg 0.12 + Rust core 验证快照 `snapshot_properties` 携带 offset、Arrow 回读。测试容器已清理。

## 3. 默认决策（不等待签字）

这些不是待办，是服务当前的实际行为：

- 未注册 `sourceSystem`/`sourceEventType` → schema enum 与 registry 双重拒绝 → DLQ，不做"先收后补"。
- `plateRaw` 不落湖仓；`plateToken` 用 HMAC-SHA256 派生；payload 默认 AES-GCM 加密，支持 key version。
- Bronze 自 `bronze_start_at` 起是唯一历史权威；`ods_raw_event_archive` 永不作回填源。
- 位点绑在 Iceberg 快照上，不依赖 Kafka consumer group offset 作为真相源。
- 契约引擎默认 `fastjsonschema`，parity 测试通过后启用；方言不兼容自动回退 `jsonschema`。

## 4. 仍待签字/部署输入（非代码缺口）

| 事项 | 现状 | 影响 |
|---|---|---|
| UUM 接口签字 | 未签 | 不影响基座；身份桥按 fail-closed 预留 |
| GaussDB CDC 能力确认 | 未签 | 不影响 Bronze；影响后续 DWS 域 |
| OBS/Catalog 版本 POC | 未签 | 生产必须选 REST Catalog + 对象存储 |
| 业务口径签字 | 未签 | 不影响原始事件入湖；影响 Gold 指标 |
| PII / 保留期签字 | 未签 | 服务按默认安全策略运行；保留期属部署配置 |
| RTO/RPO 签字 | 未签 | 灾备拓扑属部署输入 |

生产上线前需注入：Kafka broker/topic/group、Catalog 后端与凭据、warehouse 路径、AES/HMAC 密钥（K8s Secret/KMS）、`X-Internal-Token` 来源、Prometheus Remote Write/AlertManager、保留期与 compaction 周期。

## 5. 已知边界

- **单进程写入能力有限**：PyIceberg 基座适合基线验证、中小规模归档；峰值 5 万条/s 的生产归档仍由 Flink 作业承担。两者写同一张 Iceberg 表、同一套快照位点语义，切换不需改表或下游。
- **本地 Catalog 不是 HA**：`SqlCatalog(SQLite)` 仅开发用；生产必须 REST Catalog + PostgreSQL 元数据。
- **未承诺全局强一致**：Kafka/GaussDB/ES/Iceberg/StarRocks 之间按事件与对账收敛。
- **不替代在线服务**：Trino 每次扫对象存储 P95 秒级，在线大屏由 StarRocks 承接（ADR-004）。

## 6. 代码地图

| 目录 | 内容 |
|---|---|
| `src/lakehouse/` | 24 个模块：`pipeline`（摄取主循环）、`writer`（Iceberg 写入）、`offsets`（快照位点）、`envelope`/`registry`/`jcs`（契约）、`crypto`/`dq`/`dedupe`/`dlq`（质量与保护）、`api`/`metrics`（运维）、`maintenance`/`reconcile`（运维作业）、`cli`（命令入口） |
| `tests/` | 16 个测试文件，156 用例，全部离线 |
| `deploy/k8s/` | Namespace/Config/Ingest/API/NetworkPolicy/ServiceMonitor |
| `deploy/prometheus/` | 抓取配置 |
| `scripts/` | `verify_all.sh`（一键验证）、`run_local_e2e.sh`、`produce_kafka.py`、`bench.py` |
| `evidence/` | 四类验证输出，由 `verify_all.sh` 覆盖生成 |

## 7. 复现命令

```bash
cd car-monit-lakehouse
./scripts/verify_all.sh                              # 全部验证
PYTHONPATH=src python3 -m pytest tests/ -q           # 仅单测
PYTHONPATH=src python3 -m pytest tests/test_contract_engine_parity.py -q  # 仅引擎一致性
PYTHONPATH=src:scripts python3 scripts/bench.py --events 20000 --batch 20000
./scripts/run_local_e2e.sh
```

仓库级门禁：

```bash
cd ..
python3 tools/unified-platform/spec_lint.py
python3 -m pytest tools/unified-platform/tests/test_toolchain.py -q
python3 tools/unified-platform/gen_contracts.py --check
```

## 8. 提交与交付

代码分两个提交：契约 DELETE 空 payload 修复 + 湖仓基座服务。远端 `git push` 失败：

```
fatal: could not read Username for 'https://github.com'
```

沙箱无 GitHub 凭据，故以离线交付包交接，见 `/workspace/deliverables/`：

- `unified-platform.bundle`：完整 git bundle（含全部提交）
- `0001-000N-unified-platform.patch`：可 `git am` 的补丁序列
- `PUSH.md`：接收方推送步骤

接收方在具备凭据的环境执行 `git clone <bundle>` 或 `git am <patch>` 后即可推送。
