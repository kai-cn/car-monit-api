# 语言无关行为测试基准（Behavior Spec）

本目录是跨语言黑盒行为基准的规范入口。基准分为路由契约、行为场景、Oracle、Fixture、环境适配器和可审计判定。路由存在不代表行为已验证。

## 已落地资产

- `catalog/behavior-catalog.json`：从 C++ golden contract 导入的 87 条路由场景，全部显式标记为 `UNRESOLVED` 且禁用。
- `catalog/historical-case-seeds.json`：从 Go 历史对拍导入的 364 条脱敏场景种子，只保留 case ID、方法、路由模板、参数名和请求体类型。
- `catalog/read-only-endpoint-seeds.json`：将 52 条现有只读探针路径映射到 52 个唯一 GET 路由模板，不保留具体路径 ID。
- `schemas/`：场景、采集信封和副作用证据契约（JSON Schema Draft 2020-12）。
- `runner/behavior_compare.py`：离线比较器、目录校验和覆盖率报告。
- `runner/import_routes.py` / `import_historical_cases.py` / `import_readonly_endpoints.py`：可重复的路由、历史 case 与只读探针导入器。
- `runner/scenario_probe.py`：声明式 HTTP 场景采集器，支持 query/body/headers/路径参数和环境变量秘密引用。
- `runner/matrix_probe.py`：对多个语言实现运行同一批准场景集，生成每实现一个 artifact。
- `runner/matrix_compare.py`：对语言矩阵执行双向成对比较，不把 Java 隐式设为正确 Oracle。
- `catalog/approved-catalog.json`：待批准场景目录，当前仅包含一个禁用的 HTTP 404 status-only 候选场景；未获 owner 审批前不会执行。
- `adapters/target-matrix.json`：隔离目标配置，七个实现默认全部禁用。
- `runner/merge_side_effects.py`：校验并合并隔离环境适配器产生的脱敏 DB/Redis/ES/Kafka 摘要。
- `runner/validate_fixture.py`：校验合成 fixture 清单、生产数据禁用标志、生命周期脚本路径与 SHA-256；只校验不执行脚本。
- `adapters/target-matrix.example.json`：Java、Python、Go、C++、Rust、Kotlin、C# 的目标环境变量模板。
- `tests/`：比较器、导入器、探针、副作用合并和矩阵执行测试。

## P2 跨语言矩阵

`adapters/target-matrix.json` 已提交，七个目标默认全部禁用；为至少两个隔离目标设置 URL 环境变量并将对应 target 的 `enabled` 改为 `true`。`catalog/approved-catalog.json` 当前只有一个 HTTP 404 status-only 候选场景，仍为 `UNRESOLVED` 且禁用；维护者必须补齐 `oracle_record`、`fixture_ref` 和决策记录并审批后才能启用。`catalog/behavior-catalog.json` 的 87 条路由清单仍全部禁用，不是已批准的行为预期。配置文件不包含主机、端口、凭据或生产环境假设。

```bash
export BEHAVIOR_SPEC_JAVA_BASE_URL=http://127.0.0.1:9902
export BEHAVIOR_SPEC_GO_BASE_URL=http://127.0.0.1:9903

# 仅运行 catalog 中 enabled=true 且 Oracle 已批准的场景
python behavior-spec/runner/matrix_probe.py \
  --catalog behavior-spec/catalog/approved-catalog.json \
  --targets behavior-spec/adapters/target-matrix.json \
  --out-dir behavior-spec/artifacts/matrix

# 一键采集并完成全有向对拍（失败时不会比较不完整 artifact）
python behavior-spec/runner/run_matrix.py --catalog behavior-spec/catalog/approved-catalog.json --targets behavior-spec/adapters/target-matrix.json --out-dir behavior-spec/artifacts/matrix-run

# 或单独对所有实现做双向成对比较，便于发现非 Java 参考端之间的差异
python behavior-spec/runner/matrix_compare.py \
  --catalog behavior-spec/catalog/approved-catalog.json \
  --artifact java=behavior-spec/artifacts/matrix/java.json \
  --artifact go=behavior-spec/artifacts/matrix/go.json \
  --json-out behavior-spec/artifacts/matrix/report.json \
  --md-out behavior-spec/artifacts/matrix/report.md
```

安全开关：

- 默认只允许 loopback URL；远端隔离环境需同时设置目标 `allow_remote=true` 并显式传 `--allow-remote`。
- 写方法需同时设置目标 `allow_write=true` 并显式传 `--allow-write`。
- 重复写还需同时设置目标 `allow_write_repeat=true`、场景 `repeat_safe=true`，并显式传 `--allow-write-repeat`。
- 语义比较或 JSONPath 响应断言需要响应预览；必须同时设置场景 `capture_body_preview=true`、目标 `allow_response_preview=true`，并显式传 `--allow-response-preview`。只允许合成测试数据开启。
- 不执行 shell 命令、不自动重置数据库、不清理 Redis/ES/Kafka、不猜测启动参数。
- URL 不允许携带用户名、密码、query 或 fragment；凭据只能通过环境变量 header/body/path 参数注入。
- 探针只记录请求指纹，不保存请求参数值、请求体或请求头；默认不保存响应正文，只记录完整 SHA-256/字节数。精确比较可只依赖哈希。

## P3 隔离环境执行（手动 GitHub Actions）

工作流 `.github/workflows/behavior-spec-isolated.yml` 仅支持手动触发，执行前必须在仓库中准备：

1. `behavior-spec/catalog/approved-catalog.json`：只包含已裁决、已批准且具有完整请求参数/Fixture/Oracle 的场景。
2. `behavior-spec/adapters/target-matrix.json`：从示例模板复制，启用至少两个目标，并按目标设置 `allow_remote` / `allow_write`。
3. GitHub Environment `behavior-spec-isolated`：建议配置 Required reviewers、部署分支限制和最小权限。
4. 在该 Environment 中配置对应的 `BEHAVIOR_SPEC_<LANG>_BASE_URL` Secrets；只为启用的实现配置 URL。不要把凭据放入 JSON 文件。
5. 配置 Environment Variable `BEHAVIOR_SPEC_ENVIRONMENT_ID`，用于将证据关联到隔离环境。

仓库内仅提供一个禁用的 status-only 404 候选场景和全禁用的七语言目标矩阵；手动运行前必须先批准至少一个场景、启用至少两个隔离目标并配置其 GitHub Environment Secrets。该冒烟场景只保存状态码、响应长度与完整哈希，不保存错误响应正文。工作流默认只允许只读场景。写操作必须由人工触发时显式选择 `allow_write=true`，并且目标配置也必须设置 `allow_write=true`；重复写还需要额外的场景 `repeat_safe=true`、目标 `allow_write_repeat=true` 和人工输入 `allow_write_repeat=true`。响应预览默认关闭；只有合成 fixture 场景同时声明 `capture_body_preview=true`、目标配置 `allow_response_preview=true`，并由人工输入 `allow_response_preview=true` 时才会存储受限预览。即便如此，工作流也不会自动创建/重置 Fixture 或执行 setup/teardown 脚本；如果场景声明副作用且每个目标均配置对应 collector manifest，矩阵 Runner 会在 HTTP 场景前后自动采集只读证据。缺少 manifest、连接环境变量或数据源连通性时，会在第一条 HTTP 请求前失败。

工作流上传 JSON/Markdown 证据，保留 14 天。当前候选场景未启用且目标矩阵默认七个实现全部禁用；如果没有批准并启用场景、至少启用两个隔离目标，手动工作流会在预检阶段安全失败，不会向任何服务发请求。

## 现有仓库资产接入关系

| 源资产 | 规模 | 处理方式 |
| --- | ---: | --- |
| `car-monit-api-cpp/contracts/endpoints.golden.json` | 87 路由 | 导入路由场景，不推断响应预期 |
| `car-monit-api-go/docs/parity-2026-11-02/tools/cases.json` | 364 历史 case | 导入脱敏元数据种子，待 fixture 化 |
| `scripts/v3/ops/parity/endpoints/api-read-only.txt` | 52 路径 | 52/52 映射到唯一 GET 路由模板，具体 ID 不进入新基准 |
| `scripts/v3/ops/parity/endpoints/api-full.txt` | 约 80 路径 | 仅隔离环境使用 |
| `scripts/v3/ops/parity/parity_probe.py` | 现有探针 | 既有进程探针；行为场景另用声明式 HTTP 探针 |
| `scripts/v3/ops/parity/parity_compare.py` | 历史比较器 | 保留历史报告；新基准不使用全局 VOLATILE 黑名单 |

## 比较器判定原则

- 采集文件必须是 `--mode full`，每个场景必须有显式且可验证的稳定性样本；reachability 文件不能作为行为对拍输入。
- 使用 `behavior_id` 优先匹配；兼容旧探针时使用 HTTP method + 路由模板匹配，路由歧义不能通过。
- 先检查批准的预期状态码、响应头和 JSONPath 字段，再比较实现之间的状态码；两端同为 500 也不能通过预期 200 的场景。
- 精确比较使用完整 SHA-256 与字节数；语义比较只允许场景级 JSONPath 忽略规则。Status-only 场景只比较已批准的 HTTP 状态码，不读取或保存响应正文。
- `PASS_STATUS` 表示状态码契约通过；它不表示响应正文、响应头或副作用已经验证。
- 响应体截断、稳定性缺失、传输错误、空场景和未批准 Oracle 都不能通过。
- `assertions.side_effects` 对 MySQL/PostgreSQL/Redis/Elasticsearch/Kafka 的 before/after/delta 摘要做跨实现对拍；只允许计数、聚合值和 SHA-256 摘要，不允许原始业务键、文档或消息正文。
- Matrix compare 运行所有有序实现对，不默认把 Java 作为唯一基线；产品 Oracle 对每个实现独立生效。

## Oracle 治理

`JAVA_OBSERVED` 只表示 Java 当前行为的观察事实，不自动代表正确行为。每个 enabled 场景必须附带 `oracle_record`、指向 `behavior-spec/fixtures/` 下版本化合成 fixture 的 `fixture_ref`，并引用 `behavior-spec/decisions/DEC-*.md` 决策记录；批准前必须记录来源、证据、预期、数据 fixture、风险和审查人。产品规则、安全要求与 Java 现状冲突时，以经审批的 `PRODUCT_SPEC` / `SECURITY_POLICY` 为准，禁止为了“对齐”而复制已知缺陷。

## 安全边界与当前状态

- 写操作、同步任务、导出提交、Redis/ES/Kafka 副作用测试，只能在专用隔离环境中执行。
- PR 工作流只运行本地校验、Python 单元测试和静态编译，不自动调用业务 API。
- 历史 case 导入器只保存参数名与类型元数据，禁止复制真实参数值、响应正文、车辆标识、车牌、IP、Token 或凭据。
- `NONDET` 不是自动通过；至少 3 次采样用于发现不稳定，仍需按数据集、排序、时钟和异步任务归因。
- 364 条历史种子中 358 条可映射到路由模板，18 条方法与契约不一致，6 条未映射；这些情况需要单独归因。
- 87 条路由和 364 条历史种子目前均未获 Oracle 批准，不应宣称已有 451 条可执行生产级行为用例。
- 真实响应/副作用基线仍需可访问的隔离服务、可重置数据库和专用账号。本地/PR CI 不会伪造采集结果，也不会启用尚未裁决的场景。


## P4 历史对拍用例转化（待 Fixture 化草案）

历史种子不能直接进入 Runner：原始参数值和请求体已被有意删除，且种子只记录参数名称，不保留原始值类型。新增 `runner/materialize_historical_drafts.py` 将历史元数据转为可审查的请求草案，输出 `catalog/historical-execution-drafts.json`：

- 为 Query 和路径模板生成稳定的合成环境变量引用名称，不生成任何历史请求值；
- 请求体只记录历史存在性和类型，不猜测或重建正文；
- 路由未映射或 HTTP method 与路由契约不一致的种子进入隔离审查状态；
- 所有草案始终 `enabled=false`、`execution_ready=false`、`source=UNRESOLVED`，不能直接传给矩阵 Runner；
- 草案生成是 Fixture 建设的输入，不代表 Oracle 已批准或业务行为已验证。

```bash
python behavior-spec/runner/materialize_historical_drafts.py --inventory behavior-spec/catalog/historical-case-seeds.json --output behavior-spec/catalog/historical-execution-drafts.json
python behavior-spec/runner/materialize_historical_drafts.py --inventory behavior-spec/catalog/historical-case-seeds.json --output behavior-spec/catalog/historical-execution-drafts.json --check
```

草案中的环境变量仅是命名占位符。维护者仍需为每个场景建立类型明确的合成参数、隔离 Fixture、清理策略、Oracle 和决策记录；不得将生产参数或历史抓包值回填。

## P5 只读副作用采集器

已增加 `runner/collect_side_effects.py` 和 `runner/combine_side_effect_snapshots.py`。采集器按 `schemas/side-effect-collector.schema.json` 中的显式 scope 读取隔离 Fixture，并只输出聚合计数与 HMAC 摘要；它不执行 Fixture 脚本、不调用业务写接口，也不输出原始行、Redis key、ES 文档或 Kafka 消息。

支持的读取方式：
- GaussDB/PostgreSQL：使用 psycopg 3，事务设为 READ ONLY；仅查询 manifest 声明的列，并以命名空间参数过滤。
- MySQL：使用可选 PyMySQL 驱动，事务设为 READ ONLY；不支持任意 SQL 字段。
- Redis：使用 SCAN 限定 `behavior_spec:` 专属前缀，DUMP 仅在内存中参与 HMAC，不保存 key/value。
- Elasticsearch 7.x：按 namespace term 查询并滚动读取；必须提供 Fixture 内唯一且稳定的 `sort_field`，仅输出文档数和 HMAC。
- Kafka：读取 topic 元数据及 partition low/high watermark，不消费消息、不提交 offset。

安装隔离 Runner 的可选依赖：

```bash
python -m pip install -r behavior-spec/requirements-adapters.txt
```

从 `fixtures/side-effect-collector.example.json` 复制并按合成 Fixture 修改 scope。连接串、命名空间值和摘要密钥只通过环境变量注入；`BEHAVIOR_SPEC_DIGEST_KEY` 至少 32 字节，所有语言实现必须使用相同的隔离密钥，才能比较 HMAC 摘要。

```bash
python behavior-spec/runner/collect_side_effects.py --manifest behavior-spec/fixtures/side-effect-collector.json --phase before --out artifacts/before.json
# 在隔离环境执行已批准的 HTTP 场景，并保存 scenario_probe artifact
python behavior-spec/runner/collect_side_effects.py --manifest behavior-spec/fixtures/side-effect-collector.json --phase after --out artifacts/after.json
python behavior-spec/runner/combine_side_effect_snapshots.py --before artifacts/before.json --after artifacts/after.json --out artifacts/combined-side-effects.json
python behavior-spec/runner/merge_side_effects.py --artifact artifacts/java.json --snapshot artifacts/combined-side-effects.json --out artifacts/java-with-side-effects.json
```

每个语言目标都必须独立执行 before → 场景 → after；不可复用另一目标的快照。`combine_side_effect_snapshots.py` 要求 before/after 的 behavior、fixture、environment 和 scope 集合完全一致，计算有符号计数差，并把前后 HMAC 摘要加入 delta，防止只看数量相等而忽略内容不同。

安全限制：默认最多 10,000 条，硬上限 100,000 条；Redis 快照最多 16 MiB，流式 HMAC 汇总最多 64 MiB。数据库列名必须是简单标识符，查询值使用参数绑定。ES `sort_field` 必须是可排序且在 Fixture 命名空间内唯一的字段。任何采集失败都应终止本轮，不得把缺失证据当作零值。

当前 CI 只执行离线校验和单元测试，不连接真实 GaussDB、MySQL、Redis、ES 或 Kafka。真实连接器仍需在专用隔离环境完成连通性、权限、超时、快照一致性和故障恢复验收。

## P6 跨语言矩阵集成副作用采集

`matrix_probe.py` 已将 P5 的只读采集器接入目标矩阵。凡是已批准场景的 `assertions.side_effects` 非空，每个启用目标都必须在 `behavior-spec/fixtures/collectors/<variant>/<BEHAVIOR_ID>.json` 提供独立 manifest。Manifest 的 Fixture ID 必须与 Oracle 一致，system/scope 集合必须与场景断言完全一致。

执行顺序：
1. 预检所有目标 URL、场景、写权限、响应预览权限和 collector manifest；
2. 检查所有 collector 环境变量；
3. 对全部目标的数据源执行只读连通性预检；任何一个失败都在第一条 HTTP 请求前终止；
4. 每个目标/场景分别执行 before → HTTP 场景 → after；
5. 计算有符号计数差与 before/after HMAC 摘要，并写入该目标的 probe artifact；
6. 现有全有向比较器同时比较业务响应和副作用 delta。

GitHub Environment `behavior-spec-isolated` 通过 `BEHAVIOR_SPEC_COLLECTOR_ENV_JSON` Secret 提供连接环境变量映射。该 JSON 只允许包含当前启用 manifest 实际引用的环境变量名和值；未引用键、缺失键、空值都会预检失败。值只保留在 Runner 进程内，不写入报告或 artifact。

目标矩阵仍然七种语言全部禁用。启用带副作用断言的场景前，必须先为每个目标创建独立合成数据命名空间和 manifest。矩阵 Runner 不会自动运行 Fixture setup/teardown 脚本；写场景的隔离与重置仍由维护者在目标环境中准备。

## P7 显式 Fixture 生命周期执行

Fixture setup/teardown 已有独立受保护的手动工作流 `.github/workflows/behavior-spec-fixture-lifecycle.yml`，与矩阵 HTTP 执行完全分离。当前生命周期执行器支持 GaussDB、PostgreSQL、MySQL、Redis、Elasticsearch、Kafka，并支持通过 per-system lifecycle_adapters 编排多系统 Fixture。执行器在任何变更前校验所有脚本、哈希、资源范围、全部 Secrets 和全部数据源连接；setup 按 systems 顺序执行，teardown 逆序执行。所有系统均要求精确 fixture ID、受保护 Environment Secret 和 Environment ID 匹配。MySQL DDL 可能隐式提交，必须使用一次性隔离数据库和最小权限账号。工作流需要维护者先配置独立 Environment、Required reviewers、变量和专用连接 Secrets；未配置不代表已完成真实 Fixture。

```bash
python behavior-spec/runner/validate_fixture.py --manifest behavior-spec/fixtures/<fixture>.json
python behavior-spec/runner/fixture_lifecycle.py --manifest behavior-spec/fixtures/<fixture>.json --phase setup --confirm-fixture-id <fixture_id> --expected-environment <environment_id>
```

不要在普通 PR、矩阵运行器或本地开发脚本中自动执行 teardown。teardown 后仍须通过只读采集验证命名空间无残留。

## P8 历史用例证据门禁晋级

新增 `runner/promote_historical_cases.py` 和 `catalog/historical-review-ledger.json`。历史草案只能通过维护者显式填写 review ledger 晋级；工具不会恢复或猜测历史请求值。每条 APPROVED 记录必须提供完整合成场景、非 UNRESOLVED Oracle、决策 ID、带时区审批时间、Fixture manifest 和一致的 fixture_id。

晋级前会检查：
- 仅允许 `FIXTURE_REQUIRED` 草案；`ROUTE_UNMAPPED` 与 `METHOD_MISMATCH` 永远不能直接晋级，必须先修正路由/方法证据并重新生成草案；
- HTTP method/path 与历史路由模板一致，路径占位符和 Query 参数名称与种子一致；
- 所有路径参数和 Query 值由维护者提供合成值或环境变量引用，历史值不会回填；
- 历史请求体存在时，必须提供类型明确的合成 body；
- Oracle 必须明确批准且其 fixture_id 与已校验的 Fixture manifest 一致；
- 结果目录通过现有 `behavior_compare.validate_catalog` 全量校验，行为 ID 不得与既有目录冲突。

```bash
python behavior-spec/runner/promote_historical_cases.py \
  --drafts behavior-spec/catalog/historical-execution-drafts.json \
  --ledger behavior-spec/catalog/historical-review-ledger.json \
  --base-catalog behavior-spec/catalog/approved-catalog.json \
  --output artifacts/historical-promoted-catalog.json \
  --report artifacts/historical-promotion-report.json
```

当前 review ledger 为空，因此晋级数为 0；364 条历史用例仍需逐条审查、Fixture 化和 Oracle 审批。CI 会验证晋级流程和空 ledger，不会把草案自动变成可执行用例。

### P9 Redis / Elasticsearch Fixture 生命周期适配

Redis 生命周期仅支持带 TTL 的精确 SET 和精确 DELETE；key 必须以 `behavior_spec:<fixture_id>:` 开头，setup/teardown key 集合必须完全相同。Elasticsearch 生命周期仅支持创建 `behavior-spec-<fixture_id>` 索引、写入包含相同 `fixture_id` 的合成文档，并在 teardown 删除同一索引。两者都使用 JSON 声明式操作计划，不执行任意脚本或命令。

Redis Environment Secret：`BEHAVIOR_SPEC_FIXTURE_REDIS_URL`；Elasticsearch Environment Secret：`BEHAVIOR_SPEC_FIXTURE_ELASTICSEARCH_URL`。Kafka 生命周期仅创建专属 topic、投递携带 fixture_id 的合成消息并删除同一 topic；不消费消息、不提交 offset。

### P10 Kafka Fixture 生命周期

Kafka JSON 操作计划只允许创建 `behavior-spec-<fixture_id>` topic、投递 key 处于 `behavior-spec:<fixture_id>:` 命名空间且 value 携带同一 fixture_id 的合成消息，并删除该 topic。setup 与 teardown topic 必须完全一致；分区数限制为 1–16，副本数限制为 1–3。执行器只生产合成消息，不创建 Consumer、不读取消息、不提交 offset。

GitHub Environment Secret：`BEHAVIOR_SPEC_FIXTURE_KAFKA_BOOTSTRAP_SERVERS`。真实 Kafka 集群仍需专用 ACL，至少将 topic 创建/写入/删除权限限制在该 Fixture topic；禁止使用共享或生产 topic。

### P11 多系统 Fixture 编排

对数据库 + Redis + ES + Kafka 的业务行为场景，Fixture manifest 使用 lifecycle_adapters 为每个有状态系统声明独立脚本和 SHA-256。执行器在任何数据变更前完成全部系统的脚本/哈希/资源配对与连接预检；setup 顺序遵循 systems 数组，teardown 反向执行。若中途失败，可能存在部分资源已创建/清理，执行器会要求人工检查，不做未经验证的自动回滚。

多系统示例和执行边界见 `behavior-spec/fixtures/README.md`。

## P12 Java Controller 路由源码追溯

新增 `runner/import_java_route_sources.py`，CI 会 checkout 固定提交的 `kai-cn/car-monit-backend`（revision 见 `catalog/java-source-revision.json`），从真实 Spring Controller 注解提取 class-level / method-level 路由映射，并与 87 条 C++ golden route contract 对照。结果作为 GitHub Actions artifact `behavior-spec-java-route-source-inventory` 上传，保留 14 天。

追溯结果区分精确源码匹配、仅模板形状匹配（路径参数名称不同）、歧义匹配和 Java 源码未找到，并记录 Controller 类、方法、映射注解、源码相对路径以及 `@PreAuthorize` / `@Transactional` 注解是否出现。

重要限制：静态注解存在不等于运行时一定生效；`@PreAuthorize` / `@Transactional` 仅记录源码注解，不证明代理、过滤器、调用路径或运行时配置实际生效。该清单不是业务 Oracle，不自动批准任何场景，也不推断响应码、响应体或副作用。网关重写、Servlet context path、动态路由和运行时配置仍需另行验证。

更新 Java 源码基线时，必须显式修改 `catalog/java-source-revision.json` 与 workflow checkout SHA，并在 PR 中审查路由追溯差异。

## P13 Java Controller 到直接依赖调用追溯

在 P12 路由映射基础上，静态扫描器进一步记录 Controller 的字段注入依赖、方法源码行号，以及 Controller 方法体内对这些依赖的直接调用（field + method）。例如可定位某个 GET 路由直接调用哪个 Service/API Client/Redis helper 方法，为后续 Service/Mapper/外部系统副作用审查建立导航线索。

该调用清单仅是词法级直接调用，不做跨方法调用图、不推断 Service 内部实现、不把方法名映射为数据库写操作，也不证明事务/权限代理生效。所有业务副作用仍需继续追踪 Service、Mapper XML、配置、事务边界和测试证据。

## P14 Service / Mapper / 外部依赖调用追溯

CI 在 P13 Controller 直接依赖清单上，继续追踪 Controller -> Service interface -> 实现类 -> 实现方法内的直接依赖调用，并尝试把 Mapper interface 方法映射到 MyBatis XML 的 select/insert/update/delete statement ID。结果与路由清单一起作为 `behavior-spec-java-route-source-inventory` artifact 上传。

输出可用于定位：某个 Controller endpoint 调用了哪个 Service 方法、该方法由哪个实现类承接、实现方法直接调用哪些 Mapper/Redis/Kafka/HTTP Client，以及 Mapper XML 中是否存在对应 statement。实现类标注的 `@Transactional` 也只记录源码注解存在。

边界：这不是完整调用图；不解析继承的默认实现、动态代理、反射、异步事件、MyBatis Provider、XML 动态 SQL 的最终语句，也不证明某个调用在实际请求中执行。`select/insert/update/delete` 标签只说明 XML 声明类型，不能替代数据库 before/after 证据。Redis/Kafka/HTTP 依赖类型只用于导航，不自动形成副作用 Oracle。

## P15 行为 Oracle 人工审查队列

CI 将 P12 路由源码清单与 P14 Service/Mapper 追溯结果汇总为 `oracle-review-queue.json`，随同 Java 追溯 artifact 上传。每条 route 都包含 Controller 源码位置、Service 实现链、Mapper XML statement 或 Redis/Kafka/HTTP 依赖提示，并带有待填写的 Oracle/Scenario 模板。

该队列所有条目均为 `PENDING`、Oracle `approved=false`、Scenario `enabled=false`。不会自动生成 HTTP 期望状态码、响应体、分页排序、异常语义或副作用断言。源码匹配缺失、Service 实现不完整等情况会成为显式审批阻塞项。

维护者应逐条补齐：合成请求参数与 Fixture、产品规范/源码/历史对拍等证据、隔离环境响应证据、副作用 before/after 证据、决策 ID、Reviewer 和带时区审批时间。只有经过人工裁决的完整条目，才能通过 P8 晋级器写入可执行目录。

## P18 发布就绪度门禁

CI 汇总 Java 路由来源追溯、Service/Mapper 静态调用链、Oracle 审查队列、历史草案、目标矩阵、批准目录和 target-specific collector manifest，生成 `release-readiness.json`。当前预期状态为 `NOT_READY`，这不会让离线 CI 失败；它会作为明确的发布阻塞报告上传。

阻塞项包括：Java 路由来源缺口、Oracle 待审批、历史用例待晋级、可执行批准场景为空、启用目标不足两个、启用目标缺少专属副作用 manifest，以及缺少经 Reviewer/Decision ID/Artifact SHA-256 批准的真实隔离矩阵运行证据。

本地检查：

```bash
python behavior-spec/runner/audit_release_readiness.py \
  --route-inventory artifacts/behavior-spec/java-route-source-inventory.json \
  --service-trace artifacts/behavior-spec/java-service-mapper-trace.json \
  --review-queue artifacts/behavior-spec/oracle-review-queue.json \
  --historical-drafts behavior-spec/catalog/historical-execution-drafts.json \
  --historical-ledger behavior-spec/catalog/historical-review-ledger.json \
  --target-matrix behavior-spec/adapters/target-matrix.json \
  --approved-catalog behavior-spec/catalog/approved-catalog.json \
  --collector-root behavior-spec/fixtures/collectors \
  --output artifacts/behavior-spec/release-readiness.json \
  --require-ready
```

`--require-ready` 在仍有任何发布阻塞项时返回非零。真实运行证据必须附带审批人、决策 ID、隔离环境 ID 和 SHA-256；单纯提供一个运行次数不能解除门禁。

## P19 真实矩阵证据登记与审批绑定

P19 新增三项工具：

- runner/register_live_evidence.py：只从本次成功矩阵的 matrix-run.json、matrix-report.json 和每个目标的 probes/<variant>.json 生成清单。要求至少两个目标、全部有向比较无阻断且每个方向均有唯一配对、每个目标覆盖批准目录中的全部启用 behavior_id，并逐条核对 HTTP method、route template、repeat 次数、状态码、请求/响应 SHA-256 和稳定性样本；目标 build ref 与环境 ID 必须完整，响应正文预览或非空 body 均不允许进入已证明据。发布审计还会将清单中的批准目录摘要和启用 behavior ID 集合与当前 approved-catalog.json 复核，旧目录审批不能复用。
- runner/live_evidence.py：校验清单规范摘要、源提交、环境、GitHub Actions 运行信息、批准目录摘要、场景 ID 集合、文件路径和目标覆盖；审批文件必须逐字绑定清单的 evidence_sha256。
- runner/verify_live_evidence.py：对下载的 Actions artifact 逐一复算清单中的文件大小和 SHA-256，检测文件替换、丢失和路径逃逸。

清单永远由登记器标记为 PENDING_REVIEW。运行器不能生成 approved=true，也不允许通过手填运行次数解除门禁。审核人下载 behavior-spec-isolated-evidence artifact 后，必须先运行：

    python behavior-spec/runner/verify_live_evidence.py \
      --manifest downloaded/live-evidence-manifest.json \
      --artifact-root downloaded

之后人工检查目标构建版本、运行来源、矩阵对比和副作用证据。只有在受保护默认分支的 PR 中，才可同时提交以下文件：

- behavior-spec/evidence/accepted/live-matrix-manifest.json：从 Actions artifact 原样复制的清单。
- behavior-spec/evidence/accepted/live-matrix-approval.json：包含批准状态、清单摘要、环境 ID、GitHub reviewer、DEC 决策 ID、带时区审批时间和 PR review URL 的独立审批声明。

模板与完整操作步骤见 behavior-spec/evidence/README.md。离线 CI 在上述两份文件同时存在时才会向发布审计传入它们；若只提交其中一份，CI 会失败。P19 将 isolated workflow 的触发限制为 refs/heads/master，并从 GitHub Environment variables 读取每个目标的 BEHAVIOR_SPEC_<TARGET>_BUILD_REF，缺失或 unknown 时不会登记证据。

信任边界：代码会校验审批声明字段、摘要引用、环境一致性和 review URL 形状，但不会调用 GitHub API 在线确认该 URL 对应的 Review 是否为 APPROVED。因此，仓库默认分支必须启用 PR review protection，隔离 Environment 必须配置 Required reviewers；不能把 JSON 中的 reviewer 字符串本身当作身份认证。证据包保留 14 天，过期前应将清单和审批文件归档到受控版本库/证据库。

P19 不改变当前业务验收状态。当前七个目标仍默认禁用、Oracle 仍待人工审批、历史用例仍待晋级，没有真实隔离运行或经维护者批准的证据时，发布审计必须继续输出 NOT_READY。

## P20 Java 路由源码来源人工裁决

P20 新增 \`build_java_route_source_review_queue.py\` 和 \`validate_java_route_source_ledger.py\`。每次 CI 从固定 Java 源码提交生成 route inventory 后，会自动生成：

- \`java-route-source-review-queue.json\`：只包含非 \`EXACT_SOURCE_MATCH\` 的路由，带有 behavior ID、HTTP method/path、原始匹配状态和静态扫描能提供的候选源码。
- \`java-route-source-review-ledger.template.json\`：一条路由一条记录，所有 decision 初始为 \`PENDING\`，审批字段均为空。
- \`java-route-source-review-report.json\`：按当前台账输出 pending / mapped / confirmed-not-implemented 统计；仓库尚无台账时，缺省全部保留为 pending。

CI 默认读取 \`behavior-spec/catalog/java-route-source-review-ledger.json\`。维护者可从 Actions artifact 下载 ledger template，在评审后复制为该路径并提交 PR。台账绑定 \`source_revision\`、完整 route inventory SHA-256 和 behavior catalog SHA-256；Java 源码更新、路由清单变化或行为目录变化后，旧台账将失效，必须重新审查。

允许的人工裁决：

- \`MAPPED_TO_JAVA_SOURCE\`：必须引用本次固定 \`java_routes\` 中真实存在的 \`matched_source_id\`，提交至少一条 \`GATEWAY_REWRITE\` 或 \`SOURCE_REVIEW\` 证据、说明映射关系，并填写 GitHub reviewer、\`DEC-SOURCE-*\` 决策 ID 和带时区时间。
- \`CONFIRMED_NOT_IMPLEMENTED\`：必须提交 \`CONTRACT_DECISION\`、\`IMPLEMENTATION_SCOPE\` 或 \`REMOVAL_DECISION\` 证据，明确说明为什么 Java 实现中不存在该路由。
- \`PENDING\`：保留未决；允许分批审查，未提交的条目也继续按 pending 计数。

证据引用需提供 HTTPS URL、对应文件/记录 SHA-256 和说明。人工选择来源并不表示源码扫描器已经证明语义等价；审核人必须验证网关重写、参数语义、控制器调用路径及实际部署版本。

**重要：** \`CONFIRMED_NOT_IMPLEMENTED\` 只代表“缺失已经被确认”，不代表缺失可接受。它仍计入 \`java_route_source_gaps\` 并触发 \`JAVA_ROUTE_CONFIRMED_ABSENT\` 阻断。即使全部路由来源完成裁决，仍须单独完成 Oracle、Fixture、副作用和跨语言真实矩阵审核。来源裁决不会批准 Oracle，也不会修改或启用行为场景。

本地复核示例：

    python behavior-spec/runner/build_java_route_source_review_queue.py \
      --route-inventory artifacts/behavior-spec/java-route-source-inventory.json \
      --behavior-catalog behavior-spec/catalog/behavior-catalog.json \
      --output artifacts/behavior-spec/java-route-source-review-queue.json \
      --ledger-template-output artifacts/behavior-spec/java-route-source-review-ledger.template.json

    python behavior-spec/runner/validate_java_route_source_ledger.py \
      --queue artifacts/behavior-spec/java-route-source-review-queue.json \
      --route-inventory artifacts/behavior-spec/java-route-source-inventory.json \
      --behavior-catalog behavior-spec/catalog/behavior-catalog.json \
      --ledger behavior-spec/catalog/java-route-source-review-ledger.json \
      --output artifacts/behavior-spec/java-route-source-review-report.json

尚无人工台账时，validator 会成功输出 \`IN_PROGRESS\` 和完整 pending 数，不会自动产生审批。传入 \`--require-complete\` 才会在仍有未决条目时返回非零；CI 通过 readiness blocker 持续阻止将其误判为 READY。

## P21 行为 Oracle 独立审批台账

P21 新增 \`runner/manage_oracle_approval_ledger.py\`。它把源码追溯队列转换成逐路由的 Oracle 审批台账模板，并只将完整通过审核的场景输出到单独的候选批准目录。模板绑定以下五份当前基线：

- 固定 Java 源码提交和 route inventory SHA-256；
- Service/Mapper trace SHA-256；
- Oracle review queue SHA-256；
- 行为目录 SHA-256；
- P20 Java route source review report SHA-256。

生成的 \`oracle-approval-ledger.template.json\` 为每条路由创建一条 \`PENDING\` 记录，不会补写状态码、响应体、排序、分页、异常或副作用等预期业务值。维护者完成审查后，可将模板复制为 \`behavior-spec/catalog/oracle-approval-ledger.json\` 并通过 PR 提交修改。

Oracle 条目只允许三种状态：

- \`PENDING\`：尚无可验证的完整 Oracle，不产生候选执行场景。
- \`APPROVED\`：必须提交完整且启用的场景、非 \`UNRESOLVED\` 来源、明确的 HTTP 断言/比较策略、合法合成 Fixture、已创建的 \`DEC-ORACLE-*\` 决策文档、维护者身份、带时区批准时间、理由及带 SHA-256 的证据引用。
- \`REJECTED\`：必须记录拒绝理由和审核人，不产生执行场景。

对于 \`JAVA_OBSERVED\` 来源，若路由不是静态精确匹配，还必须在 P20 台账中先被裁决为 \`MAPPED_TO_JAVA_SOURCE\`。确认 Java 中不存在的路由不能用 Java Oracle 批准。即便 Oracle 条目批准，Fixture 也必须由独立 Fixture 校验器验证，完整场景必须通过 \`behavior_compare.validate_catalog\`。

CI 产生三个文件：

- \`oracle-approval-ledger.template.json\`：可供维护者编辑的全路由待审模板。
- \`oracle-approval-report.json\`：当前批准/拒绝/待审统计，并绑定本次所有输入摘要。
- \`approved-catalog.candidate.json\`：仅包含完全通过验证的显式批准场景；任何一项验证错误时，候选场景列表整体清空。

**候选批准目录不会自动成为执行目录。** 维护者仍需通过独立 PR 将审核后的场景提交到 \`behavior-spec/catalog/approved-catalog.json\`，经分支保护和 reviewer 审查后才可用于执行。P21 不会修改目标矩阵 enabled 开关，不会触发真实目标请求，也不会自动创建或伪造 Oracle 审批。

本地检查命令：

    python behavior-spec/runner/manage_oracle_approval_ledger.py \
      --route-inventory artifacts/behavior-spec/java-route-source-inventory.json \
      --service-trace artifacts/behavior-spec/java-service-mapper-trace.json \
      --oracle-queue artifacts/behavior-spec/oracle-review-queue.json \
      --behavior-catalog behavior-spec/catalog/behavior-catalog.json \
      --source-review-report artifacts/behavior-spec/java-route-source-review-report.json \
      --ledger behavior-spec/catalog/oracle-approval-ledger.json \
      --template-output artifacts/behavior-spec/oracle-approval-ledger.template.json \
      --normalized-ledger-output artifacts/behavior-spec/oracle-approval-ledger.normalized.json \
      --candidate-catalog-output artifacts/behavior-spec/approved-catalog.candidate.json \
      --report-output artifacts/behavior-spec/oracle-approval-report.json

缺少 ledger 文件时，工具会输出全部路由仍为 \`PENDING\` 的模板和空候选目录。发布审计另外校验 Oracle 审批报告所绑定的 inventory、trace、queue、behavior catalog 和来源裁决报告摘要；陈旧或被替换的审批报告会触发 \`ORACLE_APPROVAL_LEDGER_INVALID\`。


## P33 在线证据门禁静态回归测试

新增 workflow safety tests，固定检查：
- 离线工作流只授予 Actions、Contents、Pull Requests 的只读权限；
- accepted manifest 或 approval 任一文件出现时，GitHub Review/Actions run 在线核验步骤不能被条件表达式跳过；
- 手动隔离工作流必须绑定 `behavior-spec-isolated` Environment；
- 七个语言目标默认全部禁用，远端、写入、重复写和响应预览开关全部关闭；
- 在线核验器只访问固定 GitHub API 主机和本仓库，不接受用户提供的 API URL。

这些测试不读取任何 Secret 值，也不触发真实隔离工作流或业务请求。

## P32 历史执行用例人工审查材料包

CI 新增 `runner/build_historical_review_packet.py`，把 364 条历史执行草稿、脱敏种子、P22 规范化审核台账、P20 Java 来源审查、P21 Oracle 审批报告和固定源码 inventory 做 SHA-256 绑定，生成 `historical-review-packet.md`。

当前历史用例分类：
- 340 条 `FIXTURE_REQUIRED`：请求元数据可关联到 Golden Route，但原始查询值及其类型已丢弃，必须补充合成 typed values 和隔离 Fixture；
- 6 条 `ROUTE_UNMAPPED`：尚不能关联到唯一 Golden Route；
- 18 条 `METHOD_MISMATCH`：历史请求 method 与候选契约 method 不一致，不能晋级。

材料包只显示 method/path、参数名称、是否曾有 body、未解决的 Fixture 字段、来源审查状态和阻断原因，不显示也不恢复原始请求值。每条历史用例仍须满足父级 Golden Route Oracle 已批准、来源裁决无阻断、合成场景与 Fixture 完整、审核人提供决策文档及证据；该工具不会自动批准或启用任何场景。

## P31 Oracle 人工审查材料包

CI 新增 `runner/build_oracle_review_packet.py`，把 87 条 Oracle review queue 与固定 Java Service/Mapper trace、P20 来源审查报告按 method/path 关联，生成 `oracle-review-packet.md`。

每条路由展示：
- Java 路由精确匹配状态及 P20 来源审查状态；
- Controller、方法名、固定提交的源码永久链接；
- Controller 直接依赖调用；
- Service 接口调用、实现查找状态和实现引用数量；
- Oracle 审批阻断项和该路由必须完成的人工审查任务。

该材料包只整理已有静态证据，不推断 HTTP 状态码、响应正文、分页、异常或副作用。它强制要求所有输入 Oracle 仍为 `approved=false`、所有场景仍为 `enabled=false`；发现已批准或已启用条目时生成失败。材料包用于维护者逐路由审阅，不会改变 Oracle 台账或发布门禁计数。

## P27 Java 路由来源缺口候选排序

CI 新增 `runner/triage_java_route_source_gaps.py`，对 P20 中尚未精确匹配的 Java 路由来源审查项，按 HTTP method、路径序列相似度、路径词元覆盖率、Controller/方法名静态信息，生成最多 5 条候选提示。

输出机器可读的 `java-route-source-triage.json` 和人工审查用的 `java-route-source-triage.md`。每条提示包含可用于 P20 台账的稳定 `matched_source_id`、候选源码文件 SHA-256、固定 Java 提交的 GitHub 永久链接、Controller、方法名、源码行、映射注解、评分分解和 HIGH_SIMILARITY/MEDIUM_SIMILARITY/LOW_SIMILARITY 相似度分档（不是映射置信度）。生成器会在固定 backend checkout 中验证候选文件存在，并对路径越界或文件缺失 fail closed；不会读取或复制源码正文。

**该报告绝不自动映射或批准路由。** 所有条目仍保持 `PENDING`，`approved_mappings=0`，`decision_effect=NONE_SUGGESTIONS_ONLY`。即使候选评分很高，仍须人工检查类级/方法级注解、网关重写、参数语义、权限和实际部署版本，并按 P20 提交带证据的来源审查台账。

本阶段的目的是减少人工检索成本，而不是把模糊匹配升级为事实。候选排序变化不会减少 46 条来源缺口，也不会改变发布就绪度。

## P25 真实矩阵审批 Review 在线核验

`runner/verify_live_approval_review.py` 在离线发布审计前，通过只读 GitHub API 验证 `live-matrix-approval.json` 引用的真实 Review，而不再只相信 JSON 中填写的 reviewer 字符串。

核验条件：
- Review URL 必须精确指向本仓库的 `/pull/<number>#pullrequestreview-<id>`；
- GitHub API 返回的 Review ID、canonical URL、审核人和 `APPROVED` 状态必须与声明一致；
- Review 必须针对该 PR 当前 head commit，避免旧 commit 的批准在 PR 更新后继续有效；
- PR 必须已合并，且审核人不能是 PR 作者；
- 审批声明时间必须带时区，且不得早于 GitHub Review 的提交时间；
- manifest 引用的 Actions run/attempt 必须通过 API 证明已成功完成，来自 `master` 上手动触发的 `behavior-spec-isolated.yml`，且 run head SHA 与 manifest source revision 完全一致。

CI 仅在仓库出现任一 accepted live evidence 文件时执行该在线核验，并通过 `GITHUB_TOKEN` 的 `pull-requests: read` 权限访问固定的 `api.github.com` 主机。缺少 Token、API 请求失败、Review 不存在或状态不符都会失败关闭。离线单元测试使用模拟 API 响应，不会访问 GitHub。

## P24 Oracle 批准目录激活绑定

Oracle 审批报告中的 `approved_scenarios` 只代表已形成候选，不代表场景已经进入实际执行目录。发布审计现在要求：

- 必须提供通过当前 route inventory、service trace、review queue、behavior catalog、来源审查报告摘要校验的 Oracle approval report；
- 必须提供由 Oracle 审批器生成、只包含已验证启用场景的 candidate catalog；
- 活动 `approved-catalog.json` 中所有 `enabled=true` 场景，必须与候选目录中的场景 ID 集合和完整场景内容完全一致；
- 只有候选目录已被精确激活后，才计入已批准 Oracle 数量。候选未激活、活动目录被手工修改、只复制部分场景或仅保留相同 ID 但修改断言，都会继续阻断发布。

该校验允许活动目录保留禁用的模板条目，但不会允许任何未绑定候选的启用场景绕过审批链。缺少 Oracle 报告时，原始目录中的 `oracle_record.approved=true` 不会独立减少待审数量。

## P23 发布门禁 fail-closed 加固

发布审计不再从历史台账的 `decision=APPROVED` 字段直接计算批准数量。只有历史晋级器生成、并绑定当前 seeds、drafts、路由清单、行为目录、Java 来源审查、Oracle 审批、父级候选目录、规范化台账和合并候选目录 SHA-256 的 promotion report，才能计入已批准历史场景。

因此，即使有人手工把台账中的所有条目改为 `APPROVED`，但没有通过晋级器校验并生成匹配当前输入的报告，发布审计仍将 364 条草案全部视为待审。此规则同样适用于本地直接运行发布审计，避免绕开 CI 工作流后出现不同的门禁语义。

## P23 发布门禁 fail-closed 加固

发布审计不再从历史台账的 `decision=APPROVED` 字段直接计算批准数量。只有历史晋级器生成、并绑定当前 seeds、drafts、路由清单、行为目录、Java 来源审查、Oracle 审批、父级候选目录、规范化台账和合并候选目录 SHA-256 的 promotion report，才能计入已批准历史场景。

因此，即使有人手工把台账中的所有条目改为 `APPROVED`，但没有通过晋级器校验并生成匹配当前输入的报告，发布审计仍将 364 条草案全部视为待审。此规则同样适用于本地直接运行发布审计，避免绕开 CI 工作流后出现不同的门禁语义。

## P22 历史执行用例证据绑定晋级台账

P22 新增 `runner/manage_historical_promotion_ledger.py`，为历史导入的 364 条执行草稿建立逐条人工审查台账。历史请求/响应原始值没有在仓库中恢复；所有草稿继续保持 `DRAFT_NOT_EXECUTABLE`，不得作为 Golden Oracle 直接运行。

历史台账绑定以下输入的规范化 SHA-256：

- 历史种子清单和历史执行草稿；
- 固定 Java 源码提交对应的 Golden Route inventory；
- 语言无关 behavior catalog；
- P20 Java route source review report；
- P21 Oracle approval report 和父级 Oracle candidate catalog。

历史 ID（`HIST-*`）不会直接用于查询 Golden Route 来源裁决。工具按 HTTP method/path 将历史用例关联到父级 Golden Route，再读取该路由的 Java 来源裁决和 Oracle 批准状态。只有父级 Golden Route Oracle 已批准、历史路由匹配、来源裁决无阻断，并且维护者提供完整合成场景、隔离 Fixture、`DEC-HIST-*` 决策文档、带时区时间、审核理由和带 SHA-256 的证据引用，历史用例才可能进入候选目录。

台账允许 `PENDING`、`APPROVED` 和 `REJECTED`。待审和拒绝条目都不会生成可执行场景；`ROUTE_UNMAPPED`、`METHOD_MISMATCH`、父级 Oracle 未批准以及 Java 来源裁决未完成的条目不能批准晋级。候选结果只写入独立的 `approved-catalog.with-historical.candidate.json`，不会覆盖活动批准目录。

CI 会先执行 P21 Oracle ledger，再生成历史台账模板、规范化台账、候选目录和 `historical-promotion-report.json`，最后将报告摘要与所有输入摘要重新绑定到发布就绪度审计。台账、报告或候选目录任一陈旧/不一致都会触发 `HISTORICAL_PROMOTION_LEDGER_INVALID`。

当前默认台账没有人工批准：364 条仍为 pending，候选历史场景为 0。P22 不会伪造审核、不恢复历史业务值、不启用执行目标，也不会连接真实服务或数据存储。


## P23 真实矩阵证据审批的 GitHub 在线核验

P23 新增 `runner/verify_live_approval_review.py`，补齐 P19 证据审批仅校验 JSON 字段和 review URL 形状、未核验 GitHub 实际审核记录的信任缺口。只有当 accepted manifest 与 approval 两份文件同时存在时，CI 才会运行在线核验；默认无证据状态不需要网络请求。

验证器通过只读 GitHub API 读取 approval.review_url 指向的具体 PR review、PR 和仓库默认分支信息，核对：

- review ID 与 URL 中的 ID 完全一致，review 状态必须为 `APPROVED`；
- GitHub review 实际作者必须等于 approval.reviewer，且不能是 PR 作者；
- PR 必须以仓库默认分支为 base，目标仓库必须是 manifest 指定仓库；
- review 的 commit SHA 必须等于 PR 当前 head SHA，避免沿用旧提交上的批准；
- approval.approved_at 必须与 GitHub review.submitted_at 表示同一时刻；
- PR 若已关闭必须已经合并；API 请求失败或任何身份/状态不匹配均 fail closed。

在线核验生成 `live-evidence-review-verification.json`。发布审计再次校验报告的 evidence SHA-256、environment ID、review URL、reviewer 和 APPROVED 状态必须与当前证据文件一致。CI 使用 `pull-requests: read` 权限，不需要写权限或额外 PAT。

离线单元测试使用模拟 GitHub API 响应覆盖有效批准、自审、非 APPROVED 状态、reviewer 不匹配、旧 head SHA、错误 base 分支、时间不一致和未合并 PR。测试不会伪造真实线上审批，也不会改变真实矩阵证据的人工复核要求。


## P24 隔离矩阵请求前的部署身份预检

P24 将隔离环境身份检查前移到 `matrix_probe.run_matrix` 的全量预检阶段，确保首次 HTTP 请求发出前，所有启用目标都已提供部署构建标识。只要运行环境开始注入任一 live identity 变量，预检就会要求：

- `BEHAVIOR_SPEC_ENVIRONMENT_ID` 存在且符合非敏感环境标识格式；
- 每个启用目标的 `BEHAVIOR_SPEC_<VARIANT>_BUILD_REF` 均存在；
- build ref 不能是 `unknown`、`unspecified`、`latest` 或 `none`，且必须符合受限标识格式。

这些值只用于证明本次矩阵测量针对哪个隔离环境和部署版本，不会将 base URL、凭据或 Secret 写入报告。任何一个目标缺失构建标识或环境 ID 无效时，矩阵在发出第一条 HTTP 请求前整体失败。离线单元测试未注入 live identity 变量时仍可使用本地 loopback 模拟服务。

这修复了此前一个时序问题：旧流程可能先对目标发送请求，随后才在证据登记阶段发现 build ref 缺失并拒绝登记。P24 把该检查移动到请求前，避免无法形成可审计版本身份的无效运行。


## P25 目标服务运行时部署版本证明

P24 的 build ref 来自 GitHub Environment Variables，只能说明本次工作流声明了哪个版本，不能证明服务端实际运行的就是该版本。P25 新增 `runner/verify_target_build_identity.py`，在任何业务场景请求前，对每个启用目标调用只读端点 `GET /.well-known/behavior-spec-build`。

服务端必须返回严格的 JSON 对象，且只包含 `schema_version`、`variant`、`build_ref`、`environment_id` 四个字段。HTTP 状态必须为 200，Content-Type 必须是 application/json；拒绝重定向、非 JSON、超 8192 字节、额外字段、目标语言不匹配、环境 ID 不匹配或 build ref 不匹配。原始响应正文不会写入产物，只保存经过核验的身份字段和规范化 SHA-256。

矩阵运行器会在所有目标的身份核验完成后才进入业务场景执行阶段。任何目标核验失败，矩阵整体失败且不发送业务场景请求。证据登记器也会再次检查每个目标产物中的 `build_identity.verified`、目标 variant、build ref、environment ID 和摘要；没有服务端运行时证明的旧式声明不能登记为真实矩阵证据。

部署实现需要提供该只读端点后，才能安全启用对应语言目标。当前目标矩阵仍为七个目标全部禁用；P25 不会创建虚假的服务端版本响应，也不会声称已完成部署验证。


## P26 部署版本标识必须是不可变摘要

P26 收紧 P24/P25 的 build ref 格式。目标矩阵 Environment Variables 与服务端身份端点现在只接受完整 40/64 位小写 Git commit SHA，或 `sha256:<64 位小写十六进制>` 镜像 digest。普通版本号、分支名、release tag、`latest`、`unknown` 和 `unspecified` 一律拒绝，因为这些引用可能在不同时间解析到不同构建。矩阵请求前预检、服务端身份端点核验和证据登记三处使用同一规则，避免某一层接受可变标签。


## P27 运行时身份响应禁止缓存

P27 要求目标身份端点响应包含 `Cache-Control: no-store`。矩阵客户端同时发送 `Cache-Control: no-cache, no-store` 和 `Pragma: no-cache`，并拒绝缺少 `no-store` 指令的响应，防止代理或浏览器缓存旧构建身份，导致部署切换后仍误认旧版本。Java、Python、Go 服务端均设置 `Cache-Control: no-store`；端点 conformance test 覆盖缓存响应拒绝。


## P28 后端部署身份端点源码基线

P28/P30 将 Java 源码扫描固定版本更新到后端 PR #28 的不可变提交 `f7960bf4446479bf199cdad98c99070a1f2142ec`。该提交在 Java、Python、Go、Rust、C++ 五种已有服务中实现 P25 运行时构建身份端点，端点在未配置部署 SHA 或环境 ID 时 fail closed，并设置 `Cache-Control: no-store`。本仓库 CI 仍按固定 SHA 检查 Java Controller 路由来源，避免扫描到随时间变化的 backend master。

此更新依赖 `kai-cn/car-monit-backend#26` 和 `#27`。后端 PR 尚未合并前，不能把该版本视为 master 已发布实现；API PR 的 CI 仅验证该固定提交可被读取并参与静态源码扫描。


## P29 语言实现覆盖度静态审计

P29/P30 新增 `adapters/runtime-build-identity-implementation-matrix.json` 和 `runner/audit_runtime_build_identity_implementations.py`。CI 会对固定 backend commit 逐语言检查已声明实现的源码文件和关键标记，防止文档声称支持、源码却不存在或缺少匿名路由/缓存控制/环境变量校验。

当前源码状态按真实目录记录为：

- Java、Python、Go、Rust、C++：`IMPLEMENTED`，逐文件检查路由、匿名访问、环境标识、build ref 和 no-store 标记。
- Kotlin、C#：`SOURCE_NOT_PRESENT`，仓库中目前只有迁移文档，没有可供修改的服务源码。

审计报告为 `runtime-build-identity-implementation-audit.json`，记录固定源码 revision、每种语言状态和检查计数。该报告不把 pending 或 source-not-present 计为已实现，也不会自动启用任何目标。


## P32 真实隔离目标主机白名单

P32 在矩阵预检中新增 `BEHAVIOR_SPEC_ALLOWED_HOSTS` 精确主机白名单。只要运行真实隔离矩阵，所有非 loopback 目标 URL 的 hostname 必须与受保护 GitHub Environment Variable 中的一个 DNS 主机名完全一致；不支持通配符，不允许把未授权主机或生产域名误填进目标配置。缺少白名单、目标主机不匹配或列表格式非法时，在发送任何构建身份探测或业务请求前整体失败。loopback 默认也会被拒绝；仅本地测试显式设置 `BEHAVIOR_SPEC_ALLOW_LOOPBACK=true` 时放行，隔离 GitHub workflow 不设置该变量。

隔离工作流从 protected Environment 读取 `vars.BEHAVIOR_SPEC_ALLOWED_HOSTS` 并传给矩阵运行器。白名单不是 Secret，不写入报告；日志只显示哪个语言目标未通过，不打印目标 URL、认证信息或白名单内容。


## P33 远端隔离服务强制 HTTPS

P33 将远端目标 URL 限制为 HTTPS。即使目标配置 `allow_remote=true` 并显式传入 `--allow-remote`，HTTP 远端地址仍会在任何网络请求前被拒绝。只有本地 loopback 集成测试可使用 HTTP；URL 仍禁止嵌入用户名、密码、query 或 fragment。该门禁与 P32 精确主机白名单共同生效。


## P27 审批 PR 与被接受证据文件的内容绑定

P27 进一步收紧 P23 的在线审批核验：审批 URL 指向的 PR 必须已经合并到仓库默认分支，并且该 PR 的 changed-files 列表必须同时包含 accepted manifest 和 approval 两个文件。验证器随后通过 GitHub Contents API 读取该 PR 当前 head SHA 对应的两个文件，解码 JSON 并与当前发布审计实际读取的 accepted 文件逐项比较。仅仅引用一个无关 PR 的 APPROVED review，不再能为另一份证据包背书。

PR 文件列表同样完整分页；超过 100 页、缺少任一文件、PR head 文件读取失败或 JSON 内容不一致都会 fail closed。CLI 固定要求从 `behavior-spec/evidence/accepted/` 下的两个规范路径读取文件，防止调用方传入其他文件后却声称验证的是 accepted evidence。

因此，证据审批必须通过一个真正包含这两份文件的 PR：先把 manifest 和 approval 放入该 PR，审核人审阅该 PR head 并批准，随后合并；master 上的离线发布审计再在线核验相同 PR、review、head commit 和文件内容。


## P28 审批人仓库成员身份校验

P28 要求 GitHub 指定 review 的 `author_association` 必须为 `OWNER`、`MEMBER` 或 `COLLABORATOR`。仅仅能在公开仓库提交 review、但没有仓库成员/协作者关系的账号，不能作为真实矩阵证据的批准人。字段缺失或属于 `CONTRIBUTOR`、`FIRST_TIMER`、`NONE` 等其他类型时，在线验证失败关闭。验证报告记录审核人的 association，便于独立审计。

该检查使用 review API 返回的审核提交时身份关联，不需要扩大 GitHub Actions token 权限或读取仓库管理设置。


P28 的发布审计本身也会再次检查在线验证报告中的 `reviewer_association`，必须为 `OWNER`、`MEMBER` 或 `COLLABORATOR`；不能只依赖验证器前一步的状态字符串。即使报告声称 `VERIFIED`，若身份关联缺失或不受信任，`completed_live_matrix_runs` 仍计为 0。


## P29 避免证据 PR 的审批验证死锁

P27 要求审批引用的 PR 已经合并，才能把真实矩阵证据计入发布就绪度。如果在普通 `pull_request` 检查中对同一个尚未合并的证据 PR 执行该验证，就会形成循环依赖：PR 必须先通过 CI 才能合并，但验证器又要求 PR 已经合并。P29 修复该时序问题。

当 accepted manifest/approval 出现在 PR 分支时，CI 仍要求两份文件同时存在，但会跳过在线审批核验，也不会把它们传入发布审计；因此该 PR 检查不能把尚未合并的证据计为 live run。只有当工作流运行于 `refs/heads/master`（证据 PR 合并后的默认分支执行）时，CI 才在线核验 GitHub review、PR 合并状态及 PR head 中的证据文件内容，并将核验结果交给发布审计。

P29 增加工作流结构回归测试，防止未来修改重新引入 pre-merge deadlock。真实证据的最终验证仍必须发生在默认分支，且所有 Oracle、Fixture、目标矩阵及真实运行门槛仍独立生效。


## P30 远端目标运行时部署身份握手

P25 的完整 SHA / digest 只能证明 GitHub Environment 中声明的 build ref 格式不可变，不能证明目标服务实际上运行的就是该构建。P30 在任何业务行为请求和副作用采集之前，要求每个启用目标响应只读身份端点：

`GET /.well-known/behavior-spec/identity`

响应必须为不超过 4096 字节的 `application/json`，且只能包含以下四个字段：

```json
{
  "schema_version": "1.0.0",
  "environment_id": "behavior-spec-isolated",
  "variant": "java",
  "build_ref": "<完整 Git commit SHA 或 SHA-256 digest>"
}
```

`environment_id`、`variant` 和 `build_ref` 必须分别与受保护 GitHub Environment、当前目标变体和固定的 `BEHAVIOR_SPEC_<VARIANT>_BUILD_REF` 完全相等。重定向、非 JSON、额外字段、过大响应、环境/变体/构建版本不匹配或请求失败都会在首个业务场景请求前阻断整个矩阵。身份请求不携带认证头，不记录响应正文，只将规范化身份对象的 SHA-256 摘要写入目标探针证据。

每个目标探针 artifact 保存 `deployment_identity.status=VERIFIED`、环境、变体、build ref 和 identity SHA-256。证据登记器会重新核对这些字段及摘要；发布清单也保存每个目标的 identity digest。只手工填写 GitHub Environment build ref、而目标服务实际版本不匹配时，不能登记真实运行证据。

所有目标实现必须提供该端点，且不得把凭据、token、用户数据或其他 Secret 放入身份响应。当前仓库没有启用真实目标，P30 的离线测试只模拟身份端点；在七个语言目标尚未实现该协议并通过隔离环境核验前，发布状态继续为 NOT_READY。


P30 还要求所有非 loopback 远端目标使用 HTTPS；即使同时启用 CLI 与 target 的远端 opt-in，HTTP 远端地址也会在任何网络请求前被拒绝。仅本机 loopback 集成测试允许 HTTP。


## P31 语言无关部署身份 JSON Schema

P30 的部署身份协议现固化为 `behavior-spec/schemas/deployment-identity.schema.json`。它是七个目标变体（Java、Python、Go、C++、Rust、Kotlin、C#）共用的唯一字段/格式契约：严格四字段、禁止额外属性、环境 ID 正则、变体枚举以及不可变 build-ref 格式。矩阵预检器、真实证据登记器和证据清单验证器都从该 schema 读取环境 ID 与 build-ref 校验规则，并核对 schema 变体枚举与 `target-matrix.json` 完全一致；新增或移除语言目标时，必须同步更新 schema 并通过契约测试。

目标服务实现可用各自语言的类型系统实现同一 schema，但不能自行扩展响应字段或放宽 build-ref 格式。Kotlin 和 C# 目前只有迁移规格文档，没有服务源码，因此尚无可运行的端点实现；它们继续保持 disabled。


### 后端配套实现 PR

`car-monit-backend` 中已有的五种语言实现分别通过独立 PR 补充同一身份端点：Java [#29](https://github.com/kai-cn/car-monit-backend/pull/29)、Go [#30](https://github.com/kai-cn/car-monit-backend/pull/30)、Python [#31](https://github.com/kai-cn/car-monit-backend/pull/31)、Rust [#32](https://github.com/kai-cn/car-monit-backend/pull/32)、C++ [#33](https://github.com/kai-cn/car-monit-backend/pull/33)。Kotlin/C# 暂无服务源码，其迁移规格通过 [#34](https://github.com/kai-cn/car-monit-backend/pull/34) 增加强制契约。上述 PR 均须独立完成 CI 和维护者审阅后再按仓库流程合并；尚未合并不代表已部署。


### P30 build-ref 信任边界补充

`BEHAVIOR_SPEC_<VARIANT>_BUILD_REF` 是受保护运行器环境中的预期版本，不是服务端身份端点的运行时输入。每个目标服务必须从构建阶段嵌入的元数据读取自身 revision，并在工作树不干净或缺少元数据时拒绝启用身份端点；严禁直接回显同名运行时环境变量。Python 镜像构建必须传入 `--build-arg BEHAVIOR_SPEC_PYTHON_BUILD_REF=<git rev-parse HEAD>`，Go 构建必须保留 Go VCS build info，Rust 通过 `build.rs` 嵌入，C++ 由 CMake 生成头文件，Java 通过 Maven Git 元数据插件生成 `git.properties`。运行器再将服务自报的嵌入 revision 与受保护预期 SHA 精确比较。

该握手证明构建产物内嵌的源码 revision 与受保护预期值一致，不等同于签名供应链证明；如需证明构建来源和产物完整性，还需叠加签名构建证明（如 SLSA provenance）。



## P23 人工审查工作包

P23 新增 runner/build_behavior_review_packet.py，将固定 Java 源码快照、Golden Route 契约、Controller/Service/Mapper 静态追溯、Java 路由来源裁决队列、Oracle 审批队列和历史用例草稿整理为一份可分派的人工审查工作包。

CI 生成：
- artifacts/behavior-spec/behavior-review-packet.json：机器可读的逐路由审查索引，包含来源候选、Service 调用追溯、Oracle 阻断项、历史用例关联和六类输入摘要。
- artifacts/behavior-spec/behavior-review-packet.md：按 Golden Route 汇总的审查清单和审查顺序。

工作包按 method/path 关联源码路由与历史用例，并从语言无关 behavior catalog 获取稳定 behavior_id；不会假设 Java 路由扫描结果自带 Golden Route ID。非精确源码映射必须存在独立来源裁决条目；历史用例必须与历史 seed 的 case ID、method 和 path 一致。严格匹配到 Golden Route 的历史用例会挂接到对应路由；不在 Golden Route 中的路径或方法不匹配样本会进入独立的 unmapped_historical_cases 清单，标记为 BLOCKED_PENDING_ROUTE_REVIEW，不会被强行归并或丢弃。

工作包中的 EXACT_SOURCE_MATCH_REQUIRES_SEMANTIC_REVIEW 明确表示精确路径匹配仍不代表行为 Oracle 已批准。所有输入均以规范化 SHA-256 记录；工作包不写入历史请求/响应值、环境凭据或任何推测的业务预期。审查人仍须通过 P20/P21/P22 独立台账提交证据和决策，不能直接修改活动批准目录。

P23 仅生成审核导航和证据索引，不会批准 Oracle、启用目标、连接真实服务或改变发布就绪状态。

**Oracle 队列状态不是审批决定。** P23 工作包只展示 Oracle review queue 中的排队状态（`oracle_queue_state`），并将实际审批标记为 `NOT_EVALUATED`；工作包生成时尚未执行 P21 ledger 校验。经 P21 校验的 `APPROVED/REJECTED/PENDING` 决定由 P26 进度看板从规范化 ledger 读取，不能用队列中的默认 `PENDING` 替代。


P23 仅生成审核导航和证据索引，不会批准 Oracle、启用目标、连接真实服务或改变发布就绪状态。

P23 仅生成审核导航和证据索引，不会批准 Oracle、启用目标、连接真实服务或改变发布就绪状态。

P23 仅生成审核导航和证据索引，不会批准 Oracle、启用目标、连接真实服务或改变发布就绪状态。



## P24 隔离环境请求前预检

P24 新增 runner/preflight_isolated_matrix.py，并将其接入手动触发的 behavior-spec-isolated 工作流。它在 run_matrix 发出任何 HTTP 请求之前检查：
- 已批准目录是否至少包含一个启用场景，目标矩阵是否至少启用两个实现；
- 每个启用目标的 Base URL Secret 是否存在、URL 是否有效、远程目标是否使用 HTTPS、不同实现是否误指向同一个 URL；
- BEHAVIOR_SPEC_ENVIRONMENT_ID 是否存在且格式合法；
- 写请求、重复写、响应预览是否同时获得工作流输入和每个目标的显式授权；
- 含副作用断言的场景是否具有匹配的目标级 Collector Manifest，以及 Collector 环境变量是否为有效的字符串映射 JSON。

预检报告输出到 artifacts/behavior-spec/isolated-preflight-report.json。报告只记录 URL SHA-256、目标变体和授权状态，不保存 Base URL、Environment ID 原值、Collector Secret 或请求数据。任何预检错误都会以非零状态退出，阻止后续矩阵探针步骤执行。

该脚本不发 HTTP 请求、不执行 Fixture 生命周期脚本、不连接数据库或消息系统。READY 仅表示运行配置满足预检条件，不代表服务可用、行为等价或发布通过；受保护 GitHub Environment 的 Required reviewers 仍然是独立的人工审批边界。





该脚本不发 HTTP 请求、不执行 Fixture 生命周期脚本、不连接数据库或消息系统。READY 仅表示运行配置满足预检条件，不代表服务可用、行为等价或发布通过；受保护 GitHub Environment 的 Required reviewers 仍然是独立的人工审批边界。

## P25 将请求前预检绑定到真实运行证据

P25 将 P24 的 READY 预检结果纳入真实矩阵证据清单，避免预检报告与后续实际运行脱离。预检报告现在绑定固定源码提交、仓库/ref、Workflow Run ID/Attempt、approved catalog 摘要、target matrix 摘要和隔离 Environment ID 摘要。

受保护工作流会将原始 target matrix 复制到 artifacts/behavior-spec/target-matrix.json。register_live_evidence.py 只有在预检状态为 READY、工作流身份/运行编号一致、approved catalog 与 target matrix 摘要一致、环境 ID 一致且目标/场景数量与完整矩阵结果一致时，才会生成 PENDING_REVIEW 证据清单。

真实证据清单额外包含 isolated-preflight-report.json 和 target-matrix.json 两个文件记录及其字节 SHA-256。离线验收器会在下载证据后重新检查两个文件的字节摘要、target matrix 规范化摘要，以及预检报告中的 workflow/catalog/environment 绑定。任何替换、陈旧报告或不同 Workflow Run 的预检报告都会导致证据验证失败。

这项绑定只证明运行前配置检查和后续矩阵证据来自同一次受保护工作流，不代表 Oracle 已获批准或行为差异已解决。真实证据清单仍为 PENDING_REVIEW，必须另行提交维护者审批。


      --normalized-ledger-output artifacts/behavior-spec/oracle-approval-ledger.normalized.json \


## P26 跨阶段人工审查进度看板

P26 为 Oracle 审批管理器增加规范化 ledger 输出，并新增 runner/build_behavior_review_progress.py，将 P20 Java 来源裁决、P21 Oracle 审批和 P22 历史晋级三个阶段的实际台账状态叠加到 P23 审查工作包。

CI 输出：
- artifacts/behavior-spec/behavior-review-progress.json：逐条 Golden Route 的来源裁决状态、Oracle 决策、挂接历史用例决策，以及未映射历史用例的独立状态。
- artifacts/behavior-spec/behavior-review-progress.md：供维护者查看的状态总览和逐路由清单。

看板会校验源码提交、Route Inventory、behavior catalog、Service Trace、Oracle Queue、source review report、Oracle candidate、历史草稿、历史台账和历史候选目录摘要；同时重新统计各 ledger 的 PENDING/APPROVED/REJECTED 数量，并要求候选目录 ID 与实际 APPROVED 决策完全一致。报告或候选目录陈旧、台账计数不一致时，CI 直接失败，不生成看似可信的进度摘要。

该看板仅展示已经写入台账并通过校验的决策，不代替人工审核，也不把 Java 路由精确匹配等同于行为批准。待审状态保持待审，候选目录仍不自动成为活动执行目录。

P26 在叠加人工决定前会重新计算 P23 工作包自身的 `packet_sha256`，并从历史规范化 ledger 的 `PENDING + non-empty blocking_reasons` 记录重新计算 `blocked_pending_total`；摘要与实际内容不一致时拒绝生成看板。










## P27 审查人和决策归属

P27 在跨阶段进度看板中增加来源裁决、Oracle 审批和历史晋级的决策归属信息，包括 reviewer、decision_id、审核/批准时间、审核理由、证据条目数量和拒绝原因。看板只输出证据数量和决策元数据，不复制证据 URL、摘要原文或请求/响应值。

这样可以从每条 Golden Route 直接看到来源裁决和 Oracle 决策由谁签署；每条历史用例也保留独立的审核归属。缺少审批记录的 PENDING 项不会被填充虚构审核人或时间。


进度 JSON/Markdown 只导出审核人、决策 ID、时间、证据数量，以及理由/拒绝原因是否存在的布尔标记；不导出自由文本理由或拒绝原因，避免其夹带证据 URL、哈希、请求/响应内容或其他业务数据。
