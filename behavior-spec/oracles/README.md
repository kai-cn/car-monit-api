# Oracle approval

Oracle 记录必须区分观察事实与产品要求。每条启用场景至少需要：
1. 证据链接或仓库内可追溯采集记录（含实现版本、环境、fixture ID）。
2. 来源枚举：`JAVA_OBSERVED`、`PRODUCT_SPEC`、`FIXED_EXPECTATION` 或 `SECURITY_POLICY`。
3. HTTP 状态与响应字段预期；对分页、排序、数值、时间和数组顺序给出明确语义。
4. 动态字段忽略的逐场景理由；禁止复制全局 VOLATILE 黑名单。
5. 审查人、批准时间、决策记录 ID 和适用实现版本范围。

`UNRESOLVED` 场景只能采证据，不能作为通过门禁的 Oracle。
