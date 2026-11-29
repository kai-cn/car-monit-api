# Language adapters

所有实现（Java、Python、Go、C++、Rust、Kotlin、C#）只负责启动目标程序、注入隔离配置、准备 fixture、执行场景和采集副作用证据。场景 ID、输入、Oracle 和 Verdict 由本目录统一定义。

适配器输出统一 JSON envelope：
- `variant`、`build_ref`、`environment_id`；
- 每个 endpoint/action 的 `behavior_id`、method、route、status、完整 SHA-256、bytes、body truncation 标记、至少 3 次稳定性样本；
- 对 MySQL/GaussDB/PostgreSQL/Redis/Elasticsearch/Kafka 的副作用证据按 `system`、`scope`、`before`、`after`、`delta` 输出；只允许计数、聚合值和 SHA-256 摘要，不得输出原始业务键、文档、消息或记录；
- 不输出 Token、Authorization、生产数据正文或连接串。

本轮已提供通用 Python HTTP 场景探针、七语言目标矩阵配置模板、全有向矩阵比较器、统一 artifact schema、脱敏副作用快照合并器，以及 GaussDB/PostgreSQL、MySQL、Redis、Elasticsearch 7.x、Kafka 的只读快照采集器。各语言服务可由同一 HTTP 探针独立采集；GaussDB（当前配置使用 PostgreSQL JDBC 驱动）、MySQL 字典源及 Redis/ES/Kafka 的 before/after 摘要仍需在目标隔离环境中由对应适配器生成。不得将合并器存在描述为所有数据源连接器均已完成适配。
