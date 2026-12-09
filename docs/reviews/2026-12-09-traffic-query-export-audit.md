# 车辆流水查询、导出与 ES/Flink 架构代码审核报告

> 审核日期：2026-12-09  
> 审核类型：跨仓库静态代码审查 + GitHub CI/分支配置核验  
> 本报告基于以下固定提交，避免分支后续变更导致行号漂移。  
> - API：`kai-cn/car-monit-api`，`iot-flink-deepseek`，基线提交 `e1920602a9adfa88715ad1012847a536ad427e72`  
> - Backend：`kai-cn/car-monit-backend`，`master`，基线提交 `c78d3dd30b3b9f7cebe048d50ddf595916867a64`  
> - 架构依据：Backend `docs/architecture-traffic-query-design.md` v1.3  
> - 同步依据：API `docs/flink/10-CDC与ES一致性-架构设计与开发Spec.md` v0.3.5
>
> 重要范围声明：本报告针对车辆流水查询、轨迹查询、导出及其 ES/Flink 同步链路，不等同于两个仓库的全部源文件逐行审计。静态代码证据、CI 执行证据、文档自述和未执行的动态验证分别标注，不把设计目标或文档记录冒充为本次运行结果。

## 1. 审核结论

当前不能将该链路判定为生产级审核通过。已核实的核心问题包括：ES 查询和 GaussDB 全字段导出的结束时间边界语义不同；查询权限范围在带车牌分支可能改变；API 内部令牌保护没有覆盖旧 `/base/**` 查询端点；API 导出任务依赖 JVM 内存和本地文件；分页偏移量存在 int 溢出路径；ES 查询引擎默认仍为 legacy；Flink 的若干端到端验收标准未自动化或未执行。

## 2. 问题清单

### F-01：ES 查询与 GaussDB 全字段导出的时间边界不一致

**级别：P1｜状态：代码差异已证实**

- API `pro-business-api/src/main/java/com/ruoyi/base/service/v3/query/TrafficSearchService.java:112-115` 使用 `gte(start).lte(end)`，结束时间包含边界。
- API `pro-business-api/src/main/java/com/ruoyi/base/service/v3/export/ExportTaskService.java:318-321` 使用 `time >= ? AND time < ?`，结束时间不包含边界。
- API `pro-business-api/src/main/java/com/ruoyi/base/service/v3/query/TrafficTimeUtils.java:53-57` 对纯日期结束值取当天 `23:59:59.999`。

**影响：** 相同条件下，ES 展示查询和 GaussDB FULL 导出可能在结束时间点返回不同主键集合。数据库若保存微秒精度，还需验证毫秒精度转换对边界记录的影响。

**建议：** 统一使用左闭右开区间 `[start,end)`。ES 改为 `gte(start).lt(end)`；日期结束输入转换为次日零点；数据库保持 `>= start AND < end`。统一验证时区与精度。

**复现：** 插入时间为 `end-1ms`、`end`、`end+1ms` 的三条测试记录，使用相同时间窗分别执行 ES 查询和 FULL 导出，比较主键集合。

### F-02：带车牌查询分支可能跳过机构范围约束

**级别：P1｜状态：条件逻辑已证实，是否违反业务授权规则待业务方确认**

- 抓拍：`pro-business-api/src/main/java/com/ruoyi/base/controller/OdsRtSzdnSnapshotFlowAddcodeController.java:97-104`，仅在无车牌时设置 `JiAnDong`。
- 收费：`pro-business-api/src/main/java/com/ruoyi/base/controller/OdsLwzxsfsjFeeRecords01Controller.java:100-106`，仅在无车牌时设置 `JiAnDong`。
- V3 适配：`pro-business-api/src/main/java/com/ruoyi/base/service/v3/query/TrafficListFacade.java:89-92` 和 `:157-160`，仅当 flag 存在时追加固定机构编码。
- V3 请求 DTO：`pro-business-api/src/main/java/com/ruoyi/base/service/v3/query/TrafficQueryApiRequest.java:16-41` 未定义用户/租户授权范围字段。

**影响：** 如果普通账号按业务要求始终受机构约束，则带车牌查询可能不受与无车牌查询相同的机构限制。仅凭当前静态代码不能断定生产实际发生数据泄露，也不能推定车牌查询业务允许或禁止跨机构。

**建议：** 明确车牌检索授权规范；由 Backend 服务端身份上下文生成机构授权范围，并在 API 查询 DSL 中强制追加，不能依赖请求参数或可选 flag。对管理员与普通账号做正反向测试。

**复现：** 测试环境将 `sys_config:data_query` 设为非 `queryall`，使用同一非管理员账号分别发送无车牌、完整车牌、部分车牌查询，记录最终 ES DSL 中的机构过滤条件。

### F-03：API 内部令牌拦截范围未覆盖旧查询路径

**级别：P1｜状态：拦截器路径范围已证实，生产网络可达性未验证**

- `pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java:14-22` 说明内部保护目的。
- 同文件 `:39-59` 只对 `/api/v3/**` 与 `/api/v1/large/export/**` 注册拦截。
- Backend 旧接口调用：`ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiClient.java:48-54`、`:117-121`、`:145-150`。
- Backend HTTP 客户端仅在配置非空令牌时加请求头：`ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiHttpClient.java:52-81`。

**影响：** `/base/snapshotflow/list`、`/base/feerecords/list` 未被该拦截器自身保护。如果 API 端口对非可信网络可达，旧端点可能绕过这层内部令牌检查。网关、Spring Security、网络 ACL 是否另有保护尚未验证。

**建议：** 对敏感旧接口使用统一认证拦截；内部服务认证不能替代终端用户的数据权限；生产环境限制 API 网络暴露并增加审计。增加无 token、错误 token、正确 token 的集成测试。

### F-04：API 导出任务状态与文件依赖单实例内存/本地磁盘

**级别：P1｜状态：实现方式已证实，多实例故障影响依部署拓扑确定**

- `ExportTaskService.java:91-93`：任务与运行语句保存在进程内 Map。
- `ExportTaskService.java:106-110`：固定线程池在进程内执行。
- `ExportTaskService.java:163-165`：提交后保存在本机内存并直接投递 executor。
- API `application.yml:372-373`：默认工作线程数为 2，导出目录为 `${java.io.tmpdir}/car-monit-export`。
- `ExportTaskService.java:52-55` 注释说明文件落本地目录，对象存储/签名 URL 预留；`:777-778` 使用本地 FileOutputStream。

**影响：** 任务运行期间 API 实例重启会丢失运行态；多实例部署时，状态查询或下载命中另一实例可能找不到任务/文件。Backend Redis 元数据不等于 API 工作任务和文件已持久化。

**建议：** 任务状态持久化、可恢复任务队列、共享对象存储、执行节点租约/心跳和幂等恢复；补充跨实例查询及重启故障测试。

**复现：** 提交长时间 FULL 导出后重启 API；查询任务状态和下载文件。再启动两个 API 实例，确保 submit/status/download 请求被负载均衡到不同实例。

### F-05：ES 查询默认未启用

**级别：P1｜状态：配置事实已证实，不等于代码缺陷**

- API `pro-business-api/src/main/resources/application.yml:316-324` 将 `traffic.query.engine` 默认设为 `legacy`。
- 同文件内部 token 默认为空，ES bootstrap、同步、对账也有默认关闭配置。

**影响：** 部署没有显式覆盖配置时，流水查询仍走 legacy 路径。不能仅凭 V3 查询代码存在就认定生产已切到 ES。

**建议：** 将索引模板、历史回灌、读写别名、增量追平、数据对账、灰度验证、回滚演练列为切换门禁；完成门禁前不应直接更改默认引擎。

### F-06：分页偏移量 int 计算存在溢出风险

**级别：P2｜状态：代码路径已证实，运行复现需执行**

- `TrafficSearchService.java:305-310` 用 int 计算 `(pageNum - 1) * pageSize` 并校验窗口。
- `:194-197` 将该偏移量传给 ES SearchSourceBuilder。

**影响：** 极大的 pageNum 可能导致乘法溢出，校验阶段可能无法按预期拒绝，负值最终进入 ES 查询。

**建议：** 使用 long 计算并在转为 int 前做边界校验；对 `pageNum` 设置明确上限；非法值返回 400。

**复现：** 使用 `pageNum=2147483647`、`pageSize=100`，确认在生成 ES 请求前被稳定拒绝，且不生成负 from。

### F-07：查询和导出的机构授权契约不统一

**级别：P1｜状态：实现路径不同已证实，实际越权需联调验证**

- Backend 导出在 `ruoyi-system/src/main/java/com/ruoyi/manager/service/bigscreen/BigScreenExportService.java:103-114` 调用 `ExportPolicy.applyOrgScope`。
- `ExportPolicy.java:207-251` 对非管理员注入用户机构并拒绝越界机构。
- API V3 查询 DTO 没有独立授权范围字段，查询范围依赖旧 controller/facade 的 flag 机制。

**影响：** 查询与导出可能对相同用户、车牌和时间窗应用不同的范围约束。

**建议：** 建立服务端统一的授权范围模型，统一应用于 ES 查询、GaussDB FULL 导出和轨迹查询；对不同角色做跨机构负向用例。

### F-08：Flink CDC/ES 业务验收仍存在明确未闭环项

**级别：P1｜状态：Spec 自身明确记录**

API `docs/flink/10-CDC与ES一致性-架构设计与开发Spec.md`：

- `:56-66`：A1 时延 P95/P99、A2 不丢数据没有自动化；A3 幂等部分覆盖；A5 删除传播部分覆盖。
- `:62-63`：A7 全量 IDs 对账 CLI 未交付；A8 故障恢复未执行。
- `:1109-1114`：一致性校验 CLI 与 2 亿级 A8 压测尚未完成。
- `:1271-1272`：文档再次明确一致性 CLI、CDC 积压指标、route_gantries 生产者及大规模压测未闭环。

**影响：** 连通性脚本、单元测试或本地 E2E 通过，不代表上述业务级判据通过。

**建议：** 将 A1/A2/A7/A8 作为生产切换阻断项，明确测量口径、数据集、运行日志、报告产物和验收阈值。

### F-09：Backend 当前 HEAD 的 GitHub Actions CI 失败

**级别：P1｜状态：GitHub 运行记录已核实**

- [CI Run #1062](https://github.com/kai-cn/car-monit-backend/actions/runs/47295413602)
- Go job 的权限对拍失败：Java 侧 216 个权限点，Go 缺少 15 个。
- Python job 的 `tests/test_mapping_docs.py::test_generator_is_idempotent` 失败。
- 同次 run 的 Java、Rust、C++ jobs 成功。

**建议：** 修复 Go 权限点覆盖；修复 Python 文档生成器幂等性；重跑完整 CI，不能只重跑失败的独立测试而不验证工作流整体结果。

### F-10：API 最新 HEAD 没有可核实的成功 CI 证据

**级别：P1｜状态：本轮未取得对应 push workflow run / commit status**

API HEAD 为 `e1920602a9adfa88715ad1012847a536ad427e72`。GitHub commit status 查询为空，按该提交 SHA 查询 push workflow runs 也未返回记录。

**建议：** 确认 CI workflow 是否启用、事件触发条件是否覆盖该分支，使用该精确 HEAD 运行完整 CI 并保存结果。

### F-11：目标分支未启用分支保护

**级别：P1｜状态：GitHub 分支配置已证实**

- API `iot-flink-deepseek`：protected=false，required checks 未启用。
- Backend `master`：protected=false，required checks 未启用。

**建议：** 为生产分支配置 PR 审核、required status checks、禁止直接推送及必要的 CODEOWNERS 规则。

## 3. CI/仓库证据

| 仓库/分支 | 提交 | 状态 |
|---|---|---|
| API / iot-flink-deepseek | e1920602a9adfa88715ad1012847a536ad427e72 | 本轮未取得可核实 workflow/status 结果 |
| Backend / master | c78d3dd30b3b9f7cebe048d50ddf595916867a64 | CI Run #1062 failure |

## 4. 复现及验收用例

### 4.1 时间边界一致性
1. 准备三条数据：`end-1ms`、`end`、`end+1ms`。
2. 相同条件分别执行 ES 查询、FULL 导出。
3. 比较主键集合。
4. 修复后两条路径必须一致，并单测日期输入、时区、毫秒/微秒精度。

### 4.2 数据范围
1. 使用非管理员账号，设置 `data_query != queryall`。
2. 分别执行无车牌、完整车牌、部分车牌查询。
3. 检查 ES 最终 DSL。
4. 与导出结果范围进行比对。
5. 所有查询必须仅命中当前用户授权机构，除非业务规则明确定义了经授权的跨机构查询。

### 4.3 内部端点
1. 配置 `TRAFFIC_INTERNAL_TOKEN`。
2. 对 V3 与旧 `/base/**` 敏感查询接口分别发送无 token、错误 token、正确 token 请求。
3. 只有经过服务认证、用户授权和数据范围检查的请求可访问业务数据。

### 4.4 导出恢复
1. 提交长时间运行的 FULL 导出。
2. 执行中重启 API。
3. 查询状态、取消任务、下载文件。
4. 多实例部署时将提交、状态、下载请求分别路由到不同实例。
5. 验收任务状态可恢复，文件跨节点可取，重复调度不重复发布错误文件。

### 4.5 Flink 业务级验收
以 Spec A1/A2/A7/A8 为阻断门禁：时延分布、不丢数据、全量主键对账、进程/ES 故障恢复必须有真实运行结果、命令、输入数据、日志和可机器读取的报告。

## 5. 建议修复顺序

1. 数据正确性：F-01、F-06。
2. 权限一致性：F-02、F-03、F-07。
3. 导出持久化与恢复：F-04。
4. ES/Flink 上线验收：F-05、F-08、F-10。
5. 工程门禁：F-09、F-11。

## 6. 本次审查未做的事情

- 未连接生产 GaussDB、Kafka、Flink、Elasticsearch 实例执行动态验证。
- 未在本次会话运行完整 Maven/Gradle 构建或所有测试。
- 未证明 API 旧路由可被公网访问；网络层/网关配置需现场核验。
- 未判断带车牌跨机构查询是否违反已批准业务规范。
- 未修改上述代码，也未将任何风险项伪装成已修复。

本报告应作为代码修复及后续动态验证的审计清单使用。每项问题都需在修复 PR 中附带测试结果，之后以新的提交 SHA 重新审核。
