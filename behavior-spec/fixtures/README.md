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


## 显式 Fixture 生命周期执行（P7）

Fixture 生命周期与行为矩阵严格分离。matrix_probe.py 永远不会执行 setup/teardown；只有维护者手动触发 .github/workflows/behavior-spec-fixture-lifecycle.yml，并通过独立 GitHub Environment behavior-spec-fixture-lifecycle 的审批后，才可能执行脚本。

当前自动执行适配器仅支持一个数据库系统的普通 SQL Fixture：gaussdb、postgresql 或 mysql。一个 manifest 若声明多个有状态系统，或声明 Redis、Elasticsearch、Kafka 等尚无生命周期执行适配器的系统，将 fail closed；不得把采集器只读能力误认为已具备创建/清理能力。SQL 文件必须位于 behavior-spec/fixtures/ 下、扩展名为 .sql，且 SHA-256 必须与 manifest 一致。psql/mysql 客户端指令（如 \\connect、DELIMITER）不支持。

### 手动执行前置条件

1. 在 GitHub 仓库 Settings → Environments 创建 behavior-spec-fixture-lifecycle，配置必需 Reviewer 和部署分支限制；没有 Environment 审批保护时不要执行。
2. 在该 Environment 设置 BEHAVIOR_SPEC_FIXTURE_ENVIRONMENT_ID，并配置 BEHAVIOR_SPEC_ALLOW_FIXTURE_LIFECYCLE Secret，其值必须与本次唯一允许执行的 fixture_id 完全一致。每次更换 Fixture 授权对象都要人工更新该 Secret。
3. 只配置指向一次性隔离数据库的专用账号连接 Secret：BEHAVIOR_SPEC_FIXTURE_GAUSSDB_DSN、BEHAVIOR_SPEC_FIXTURE_POSTGRESQL_DSN 或 BEHAVIOR_SPEC_FIXTURE_MYSQL_DSN。账号应只对专用测试库/Schema 有权限，禁止使用生产账号；MySQL DDL 可能隐式提交，不能依赖事务回滚作为清理保障。
4. 审查 manifest、setup/teardown SQL、Fixture namespace、脚本哈希及数据库权限后，在 Actions 手动运行 workflow，填写精确 fixture_id、manifest 路径和 phase。setup 与 teardown 必须分别人工触发。
5. teardown 后必须通过只读副作用采集器验证命名空间无残留；生命周期命令成功不等于清理完整，也不等于 Oracle 已批准。

执行器有三重门禁：CLI 精确 --confirm-fixture-id、manifest/environment ID 匹配、受保护 Environment Secret 精确匹配。所有脚本在连接数据库前完成路径与哈希校验。数据库异常日志只输出异常类型，不回显连接串或驱动异常详情。执行器不支持任意 shell、Python 或客户端脚本。

该 workflow 目前只是代码交付；仓库维护者仍需配置 Environment Reviewer、变量和一次性数据库 Secrets。没有这些外部资源时，不声称已执行真实 Fixture。