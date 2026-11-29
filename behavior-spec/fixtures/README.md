# Fixture governance

所有 fixture 必须是可重复创建、可重复清理的合成数据。禁止从生产库复制原始记录作为测试输入。

每个 fixture 应记录：
- 唯一 `fixture_id`、适用数据库/缓存/消息系统和版本；
- 创建脚本与销毁脚本的相对路径及 SHA-256；
- 前置条件、依赖服务、预期行数/键数；
- 是否允许并发执行、是否可重放；
- 敏感字段的合成策略。

写操作、同步任务、导出任务和消息消费场景必须声明隔离命名空间，并验证清理后无残留。数据库断言使用主键/业务键集合及计数，不应只比较总行数。


## car-monit-api 数据源标识

当前 Java 配置将主业务数据源标记为 GaussDB，连接使用 PostgreSQL JDBC 驱动；另有 MySQL 字典/同步数据源，并配置 Redis、Elasticsearch 和 Kafka。行为基准因此将 `gaussdb` 作为独立逻辑系统标识保留，同时保留 `postgresql` 以支持真正的 PostgreSQL 测试部署。不要仅凭 JDBC 驱动名称将 GaussDB 的业务证据误标为通用 PostgreSQL。


## 副作用采集器要求

`side-effect-collector.example.json` 仅是配置模板。GaussDB/PostgreSQL 和 MySQL scope 必须指定专用 Fixture 命名空间列、显式列投影及稳定排序键；Redis 必须使用 `behavior_spec:` 前缀；ES 必须使用 Fixture 命名空间过滤，并提供可排序且唯一的 `sort_field`；Kafka 必须使用专属 topic。所有连接信息和命名空间值均由环境变量注入。采集器只读，不会创建、修改或清理 Fixture。
