# Language adapters

所有实现（Java、Python、Go、C++、Rust、Kotlin、C#）只负责启动目标程序、注入隔离配置、准备 fixture 和执行场景；统一 matrix runner 负责 HTTP 行为采集与副作用证据采集。场景 ID、输入、Oracle 和 Verdict 由本目录统一定义。

适配器输出统一 JSON envelope：
- `variant`、`build_ref`、`environment_id`；
- 每个 endpoint/action 的 `behavior_id`、method、route、status、完整 SHA-256、bytes、body truncation 标记、至少 3 次稳定性样本；
- 对 MySQL/GaussDB/PostgreSQL/Redis/Elasticsearch/Kafka 的副作用证据按 `system`、`scope`、`before`、`after`、`delta` 输出；只允许计数、聚合值和 SHA-256 摘要，不得输出原始业务键、文档、消息或记录；
- 不输出 Token、Authorization、生产数据正文或连接串。

本轮已提供通用 Python HTTP 场景探针、七语言目标矩阵配置模板、全有向矩阵比较器、统一 artifact schema、脱敏副作用快照合并器，以及 GaussDB/PostgreSQL、MySQL、Redis、Elasticsearch 7.x、Kafka 的只读快照采集器。各语言服务可由同一 HTTP 探针独立采集；GaussDB（当前配置使用 PostgreSQL JDBC 驱动）、MySQL 字典源及 Redis/ES/Kafka 的 before/after 摘要仍需在目标隔离环境中由对应适配器生成。不得将合并器存在描述为所有数据源连接器均已完成适配。


## Matrix 副作用自动采集

当场景的 `assertions.side_effects` 非空时，每个启用目标必须配置 `side_effect_manifest_dir=behavior-spec/fixtures/collectors/<variant>`，并在该目录中为每个 `behavior_id` 放置独立 JSON manifest。每个目标使用自己的连接环境变量和隔离命名空间；manifest 的 `fixture_id` 必须与已批准 Oracle 一致，system/scope 集合必须与场景断言完全一致。

`matrix_probe.py` 会先校验所有目标、场景、manifest 和连接环境变量，再对所有数据源执行只读连通性预检；任何目标预检失败都会阻止全部 HTTP 请求。实际执行时，每个目标/场景按 before → HTTP → after 采集，生成 signed delta 和 HMAC 状态摘要，再并入该目标的 probe artifact。GitHub Actions 通过单个 `BEHAVIOR_SPEC_COLLECTOR_ENV_JSON` Environment Secret 注入连接环境变量映射；只允许包含当前启用场景 manifest 实际引用的环境变量名。
