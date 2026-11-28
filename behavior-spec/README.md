# 语言无关行为测试基准（Behavior Spec）

本目录是跨语言黑盒行为基准的规范入口。基准分为两类资产：**路由契约**（证明路由清单）与**行为场景**（证明输入、响应、状态和副作用语义）。路由存在不代表行为已验证。

## 已落地资产

- `catalog/behavior-catalog.json`：从 C++ golden contract 导入的 87 条路由场景，全部显式标记为 `UNRESOLVED` 且禁用。
- `catalog/historical-case-seeds.json`：从 Go 历史对拍导入的 364 条场景种子，只保留 case ID、方法、路由模板、参数名和请求体类型，不包含参数值、请求体内容或响应数据。
- `schemas/behavior-catalog.schema.json`、`schemas/probe-artifact.schema.json`、`schemas/side-effect-snapshot.schema.json`：场景、采集信封和副作用证据契约（Draft 2020-12）。
- `runner/behavior_compare.py`：离线比较器、目录校验和覆盖率报告。
- `runner/import_routes.py`：从路由 golden contract 可重复生成路由场景目录。
- `runner/import_historical_cases.py`：从历史 case 清单生成脱敏场景种子。
- `tests/test_behavior_compare.py`：比较器安全边界和匹配逻辑单元测试。

## 现有仓库资产接入关系

| 源资产 | 规模 | 处理方式 |
| --- | ---: | --- |
| `car-monit-api-cpp/contracts/endpoints.golden.json` | 87 路由 | 导入路由场景，不推断响应预期 |
| `car-monit-api-go/docs/parity-2026-11-02/tools/cases.json` | 364 历史 case | 导入脱敏元数据种子，待 fixture 化（358 条匹配路由模板；18 条方法与路由契约不一致；6 条未映射） |
| `scripts/v3/ops/parity/endpoints/api-read-only.txt` | 52 路径 | 保留为只读探针清单 |
| `scripts/v3/ops/parity/endpoints/api-full.txt` | 约 80 路径 | 仅隔离环境中使用 |
| `scripts/v3/ops/parity/parity_probe.py` | 现有探针 | 增加完整响应哈希、截断标识和多次稳定性采样 |
| `scripts/v3/ops/parity/parity_compare.py` | 历史比较器 | 保留历史报告；新基准不使用全局 VOLATILE 黑名单 |

## 快速使用

```bash
python behavior-spec/runner/behavior_compare.py validate --catalog behavior-spec/catalog/behavior-catalog.json
python behavior-spec/runner/behavior_compare.py validate-artifact --artifact behavior-spec/artifacts/java-health.json
python behavior-spec/runner/behavior_compare.py coverage --catalog behavior-spec/catalog/behavior-catalog.json --json-out artifacts/coverage.json --md-out artifacts/coverage.md

# 检查路由目录是否与 golden contract 一致
python behavior-spec/runner/import_routes.py --contract car-monit-api-cpp/contracts/endpoints.golden.json --output behavior-spec/catalog/behavior-catalog.json --check

# 检查历史 case 脱敏种子是否可重复生成
python behavior-spec/runner/import_historical_cases.py --cases car-monit-api-go/docs/parity-2026-11-02/tools/cases.json --contract car-monit-api-cpp/contracts/endpoints.golden.json --output behavior-spec/catalog/historical-case-seeds.json --check

# 运行单个声明式 HTTP 场景（默认 loopback、GET 三次采样；认证值从环境变量读取）
python behavior-spec/runner/scenario_probe.py --scenario behavior-spec/scenarios/example-health.json --base-url http://127.0.0.1:9902 --variant java --out behavior-spec/artifacts/java-health.json

# 合并隔离环境适配器生成的脱敏 DB/Redis/ES/Kafka 摘要
python behavior-spec/runner/merge_side_effects.py --artifact behavior-spec/artifacts/java-sync.json --snapshot behavior-spec/artifacts/java-sync-side-effects.json --out behavior-spec/artifacts/java-sync-complete.json

# 只比较 parity_probe.py --mode full 或 scenario_probe.py 的 JSON 采集文件
python behavior-spec/runner/behavior_compare.py compare --catalog behavior-spec/catalog/approved-catalog.json --baseline behavior-spec/artifacts/java.json --candidate behavior-spec/artifacts/go.json --json-out behavior-spec/artifacts/diff.json --md-out behavior-spec/artifacts/diff.md
```

## 比较器判定原则

- 采集文件必须是 `--mode full`，每个场景必须有显式 `stable=true`；reachability 文件不能作为行为对拍输入。
- 使用 `behavior_id` 优先匹配场景探针；兼容旧探针时再使用 HTTP method + 路由模板匹配，`/{id}` 匹配单个路径段；多条匹配属于 `AMBIGUOUS_ROUTE`。
- `scenario_probe.py` 支持 Query/JSON Body/环境变量密钥占位符，输出请求指纹而不落盘请求参数值或请求头；默认只允许 loopback，写方法和远端目标必须显式授权。
- 先检查已批准的预期状态码、响应头和 JSONPath 字段，再比较两端状态码；两端同为 500 也不能通过预期 200 的场景。
- 精确比较优先使用完整 SHA-256 与字节数；语义比较只允许场景级 JSONPath 忽略规则。
- 响应体截断、稳定性缺失、传输错误、路由歧义都不能通过。
- 0 场景对拍返回非零退出码，避免空集假绿。
- 可用 `assertions.side_effects` 对 MySQL/PostgreSQL/Redis/Elasticsearch/Kafka 的 before/after/delta 摘要做跨实现对拍；只允许输出计数与摘要，不允许输出原始业务键或消息正文。副作用采集文件先经 `merge_side_effects.py` 的白名单校验，再并入 HTTP artifact。

## Verdict

| Verdict | 含义 | 门禁 |
| --- | --- | --- |
| `PASS_EXACT` / `PASS_SEMANTIC` | 精确/场景规则下语义一致 | 通过 |
| `DIFF_EXPECTATION` | 候选实现违反已批准预期 | 失败 |
| `BASELINE_DEFECT` | 基线实现违反预期、候选实现符合预期 | 记录为迁移修复，不阻断 |
| `WAIVED` | 有审批且未过期的显式豁免 | 不阻断，但保留原始 Verdict 和豁免 ID |
| `UNSUPPORTED` | 候选变体被场景明确标记为不支持 | 失败 |
| `DIFF_STATUS` / `DIFF_BODY` | 两端行为不同 | 失败 |
| `MISSING_ROUTE` / `AMBIGUOUS_ROUTE` | 路由缺失或匹配不唯一 | 失败 |
| `NONDET` | 多次采样不稳定 | 不通过，需归因 |
| `MISSING_SIDE_EFFECT` / `DIFF_SIDE_EFFECT` | 数据库、缓存、搜索索引或消息副作用缺失/不一致 | 失败 |
| `UNRESOLVED` | 没有批准的 Oracle | 不通过 |
| `INVALID_ENV` | 采集不完整或环境不满足比较条件 | 失败 |

## Oracle 治理

`JAVA_OBSERVED` 只表示 Java 当前行为的观察事实，不自动代表正确行为。批准场景前必须记录来源、证据、预期、数据 fixture、风险和审查人。产品规则、安全要求与 Java 现状冲突时，以经审批的 `PRODUCT_SPEC` / `SECURITY_POLICY` 为准，禁止为了“对齐”而复制已知缺陷。

## 安全边界

- 写操作、同步任务、导出提交、Redis/ES/Kafka 副作用测试，只能在专用隔离环境中执行。
- PR 工作流只运行本地校验、Python 单元测试和静态编译，不自动调用业务 API。
- 历史 case 导入器仅保存参数名与类型元数据，禁止复制真实参数值、响应正文、车辆标识、车牌、IP、Token 或凭据。
- `NONDET` 不是自动通过；至少 3 次采样用于发现不稳定，仍需按数据集、排序、时钟和异步任务归因。
- 只有带审批人、理由、批准时间和过期时间的 waiver 才能转为 `WAIVED`；过期 waiver 自动恢复原始失败 Verdict。
- 当已批准产品 Oracle 证明候选实现正确而基线实现错误时，标记 `BASELINE_DEFECT`，避免把迁移修复误判为回归。
- 364 条历史种子中 358 条可映射到路由模板，18 条方法与契约不一致，6 条未映射；这些情况需要单独归因，不能自动视为实现缺陷或自动忽略。
- 87 条路由和 364 条历史种子目前均未获 Oracle 批准，不应宣称已有 451 条可执行生产级行为用例。

## 实施边界

本阶段完成 P0 比较器加固、P1 路由目录导入和历史场景脱敏盘点。真正的响应行为基线仍需在可访问的隔离服务、可重置数据库和专用账号上采集；本次执行环境没有提供可验证的目标服务地址、凭据或隔离数据集，因此不会伪造采集结果或启用场景。
