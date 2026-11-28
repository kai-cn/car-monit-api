# 语言无关行为测试基准（Behavior Spec）

本目录是跨语言黑盒行为基准的唯一规范入口。它不替代既有的路由黄金文件、HTTP 探针和历史对拍报告，而是在它们之上增加稳定的场景 ID、行为来源、逐场景比较策略和可审计判定。

## 本次落地范围（P0）

- 定义场景清单格式及行为来源枚举。
- 提供离线比较器：读取现有 `parity_probe.py` 产生的 JSON 采集文件，不启动服务、不访问数据库、不发送请求。
- 比较规则必须按场景显式声明；禁止全局忽略 `timestamp`、`id`、`total` 等字段。
- 对缺失端点、HTTP 状态差异、响应体差异、探针不稳定分别给出判定；`NONDET` 不是通过。
- 提供无网络、无外部依赖的单元测试及 PR 校验工作流。

## 目录

- `catalog/behavior-catalog.json`：行为场景清单。
- `schemas/behavior-catalog.schema.json`：清单 JSON Schema（Draft 2020-12）。
- `runner/behavior_compare.py`：离线采集结果比较器。
- `tests/test_behavior_compare.py`：标准库单元测试。

## 场景清单约定

每个场景必须有稳定且不可复用的 `behavior_id`、业务域、行为描述、HTTP 方法/路径、风险级别、行为来源和断言。行为来源只能是：

- `JAVA_OBSERVED`：当前 Java 生产实现的实测行为，仅表示观察事实，不自动等于产品正确性。
- `PRODUCT_SPEC`：经确认的产品/接口规范。
- `FIXED_EXPECTATION`：由确定性规则推导的固定预期。
- `SECURITY_POLICY`：安全策略要求。
- `UNRESOLVED`：尚未裁决；允许采集证据，不允许作为通过基线。

比较规则使用 `ignore_json_paths`，且只对当前场景生效。只有在确认字段确属非业务波动后才可加入；忽略规则必须在 PR 中说明理由。默认比较 HTTP 状态码、响应体结构和值。数组默认保序。

## 使用

```bash
# 校验场景清单
python behavior-spec/runner/behavior_compare.py validate \
  --catalog behavior-spec/catalog/behavior-catalog.json

# 比较两个由 parity_probe.py 生成的采集文件
python behavior-spec/runner/behavior_compare.py compare \
  --catalog behavior-spec/catalog/behavior-catalog.json \
  --baseline artifacts/java.json \
  --candidate artifacts/go.json \
  --json-out artifacts/behavior-diff.json \
  --md-out artifacts/behavior-diff.md
```

比较器只消费采集文件，不执行 HTTP 请求。现有探针仍负责采集；建议先用 `--mode full --check-stability` 生成证据。比较器不会将 NONDET、UNRESOLVED 或缺失场景当作 PASS。

## Verdict

| Verdict | 含义 | 严格门禁 |
| --- | --- | --- |
| `PASS_EXACT` | 状态码及原始响应体完全一致 | 通过 |
| `PASS_SEMANTIC` | 状态码一致，按本场景显式规则规范化后相等 | 通过 |
| `DIFF_STATUS` | HTTP 状态码不同 | 失败 |
| `DIFF_BODY` | 响应体不一致 | 失败 |
| `MISSING_ROUTE` | 基线或候选采集缺少场景 | 失败 |
| `NONDET` | 任一侧探针重复采集不稳定 | 不通过，需复测/归因 |
| `UNRESOLVED` | 场景行为来源尚未裁决 | 不通过 |
| `INVALID_ENV` | 采集文件缺失或结构无效 | 失败 |

## 安全边界

- PR 默认只运行本目录的离线校验和单元测试。
- 不在 PR 中自动调用写接口、同步接口、导出提交接口或生产环境。
- 真实服务对拍必须使用隔离环境、专用测试账号、可重置数据集；写场景另行审批。
- 不得把真实车辆标识、个人信息、凭据、Token 或生产响应原文提交到仓库。
- 目前本目录尚未包含业务场景的已裁决预期；初始 catalog 明确标记为 `UNRESOLVED`，不得将它误读为已完成业务基准。

## 与现有资产的关系

- 路由事实继续以 `car-monit-api-cpp/contracts/endpoints.golden.json` 为路由契约来源之一。
- 既有探针 `scripts/v3/ops/parity/parity_probe.py` 负责采集。
- 本比较器取代“全局字段黑名单”式的宽松比较，不修改既有探针和历史报告。
- 现有 `scripts/v3/ops/parity/endpoints/api-read-only.txt` 仍是只读采集端点集；场景化时逐步映射到本目录稳定 ID。
