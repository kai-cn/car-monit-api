# Language adapters

所有实现（Java、Python、Go、C++、Rust、Kotlin、C#）只负责启动目标程序、注入隔离配置、准备 fixture、执行场景和采集副作用证据。场景 ID、输入、Oracle 和 Verdict 由本目录统一定义。

适配器输出统一 JSON envelope：
- `variant`、`build_ref`、`environment_id`；
- 每个 endpoint/action 的 `behavior_id`、method、route、status、完整 SHA-256、bytes、body truncation 标记、至少 3 次稳定性样本；
- 对 DB/Redis/ES/Kafka 的副作用证据只输出脱敏键、计数和集合摘要；
- 不输出 Token、Authorization、生产数据正文或连接串。

本轮已提供通用 Python HTTP 场景探针。其它语言适配器和数据库/消息副作用适配器尚未接入；不得将 Python 探针的存在描述为所有语言均已完成适配。
