# Scenario definitions

场景必须使用稳定 `behavior_id`，并同时定义输入、预期和比较策略。历史场景种子不能直接执行：它们故意不包含原始参数值，需要从合成 fixture 中补齐。

推荐场景结构：
- `behavior_id`、`method`、`path`：稳定身份与 HTTP 请求目标。
- `path` 使用 `/{id}` 路由模板；`path_params` 提供运行时路径参数。路径参数、Query、Header 和 Body 的运行时值不会写入 artifact，只保留请求指纹。
- `query`、`headers`、`body`：请求数据；敏感值只能用 `{"$env":"ENV_NAME"}` 或 `${ENV_NAME}` 引用环境变量。
- `repeat`：只读请求默认 3 次；写请求默认 1 次。
- `repeat_safe=true`：仅当写操作经证明可重复且幂等时才可设置。
- `assertions`：状态码、body 类型、JSONPath 等待验证预期。
- `comparison`：`exact`、`semantic` 或 `observe`。

`scenario_probe.py` 只执行单个 HTTP 场景；数据库/Redis/ES/Kafka 副作用断言应由隔离环境适配器实现，不得假装 HTTP 响应相等就代表副作用相等。
