# car-monit-api 语言无关行为测试基准建设规范

**文档版本：** 2.0.0
**编制日期：** 2026-11-29
**适用仓库：** `kai-cn/car-monit-api`
**主要参考实现：** Java `pro-business-api`
**首期验证对象：** Java、Python、Go
**扩展对象：** C++、Rust、C#、Kotlin
**核心目标：** 建立独立于编程语言、框架和具体实现的生产级行为测试基准

# 1. 本次源码审阅结论

## 1.1 仓库实际情况

审阅对象：

- [car-monit-api](https://github.com/kai-cn/car-monit-api)
- [car-monit-backend](https://github.com/kai-cn/car-monit-backend)

本规范以 `car-monit-api` 为主要对象。

截至本次审阅，`car-monit-api` 并不是一个单纯的 Python 项目，而是一个包含 Java 原始实现和多语言迁移实现的多语言仓库。

仓库主要结构：

```
car-monit-api/
│
├── pom.xml
│
├── pro-base-common/
│   └── src/main/java/com/ruoyi/common/
│
├── pro-business-api/
│   └── src/main/java/com/ruoyi/
│
├── car-monit-api-python/
│   ├── app/
│   ├── com/
│   ├── java/
│   ├── javax/
│   ├── org/
│   ├── pro-base-common/
│   ├── pro-business-api/
│   ├── tests/
│   ├── tools/
│   └── scripts/
│
├── car-monit-api-go/
│
├── car-monit-api-cpp/
│
├── car-monit-api-rust/
│
├── car-monit-api-csharp/
│
├── car-monit-api-kotlin/
│
├── scripts/
│   └── v3/ops/parity/
│
├── docs/
│
└── .github/
    └── workflows/
```

Java 根工程：

- Maven 多模块项目。
- Spring Boot 2.7.18。
- Java 编译目标为 Java 8。
- 主要模块为 `pro-base-common` 和 `pro-business-api`。
- 数据访问主要通过 MyBatis Mapper 和 XML 实现。

对应源码：

- [根 pom.xml](https://github.com/kai-cn/car-monit-api/blob/master/pom.xml)
- [pro-business-api](https://github.com/kai-cn/car-monit-api/tree/master/pro-business-api)
- [pro-base-common](https://github.com/kai-cn/car-monit-api/tree/master/pro-base-common)

## 1.2 一个重要修正：项目不是没有测试资产

源码审阅发现，仓库已经存在以下资产：

| 现有资产                   | 位置                                           | 当前用途                    |
| -------------------------- | ---------------------------------------------- | --------------------------- |
| Java API 路由清单          | `scripts/v3/ops/parity/endpoints/`             | API 端点探测                |
| Java/Go 原始 HTTP 对拍记录 | `car-monit-api-go/docs/parity-2026-11-02/raw/` | 保存真实请求响应            |
| Java/Python 对齐测试       | `car-monit-api-python/tests/`                  | Python 实现测试             |
| Python 中间件集成测试      | `car-monit-api-python/tests/business/`         | 数据库、Redis、ES、Kafka 等 |
| 路由生成与检查             | `car-monit-api-python/tools/`                  | Java 路由与 Python 路由对齐 |
| C++ 路由黄金文件           | `car-monit-api-cpp/contracts/`                 | 路由和响应形态验证          |
| Java/Python 全量对拍记录   | `car-monit-api-python/docs/`                   | 迁移验证证据                |
| 跨语言 CI                  | `.github/workflows/`                           | 自动化构建和验证            |

因此，之前方案中的“从零构建完整测试执行器”需要调整。

**正确方向：保留并整合已有工具，将分散的路由清单、HTTP 样本、差异报告和测试数据统一为正式行为测试资产。**

## 1.3 现有测试与正式行为基准的区别

必须区分四种资产：

1. 语言内部单元测试。
2. API 路由和响应结构检查。
3. Java 与其他语言的实际 HTTP 对拍。
4. 完整的跨语言业务行为测试基准。

目前已经存在前面三类资产的不同程度实现，但它们还不能自动等同于完整的、可复用的语言无关行为测试集。

例如：

- Python pytest 测试可以验证 Python 内部实现，但不应成为其他语言必须依赖的测试框架。
- `endpoints.golden.json` 可以验证路由存在，但不能验证业务数据是否正确。
- HTTP 对拍可以验证响应，但如果没有固定数据库、Redis 和下游状态，响应差异可能来自测试环境而不是代码。
- 只比较 JSON 结构不能证明两个系统的业务行为一致。

本规范的建设重点是补齐这四类资产之间的连接。

# 2. Java 原始实现的实际结构

## 2.1 Maven 模块

根 `pom.xml` 定义：

```
pro-base-common
pro-business-api
```

其中：

### pro-base-common

公共基础设施和框架适配：

```
com/ruoyi/common/
├── annotation/
├── config/
│   ├── base/
│   ├── interceptor/
│   └── writer/
├── constant/
├── core/
│   ├── controller/
│   ├── domain/
│   ├── page/
│   └── redis/
├── exception/
└── utils/
```

行为测试重点：

- 统一响应格式。
- 分页数据格式。
- Redis 序列化。
- Redis 缓存。
- 参数转换。
- 日期工具。
- 字符串和 SQL 工具。
- 异常和状态码。
- 公共 Controller 行为。

### pro-business-api

主要业务模块：

```
com/ruoyi/
├── base/
│   ├── config/
│   ├── controller/
│   ├── device/
│   ├── domain/
│   ├── flink/
│   ├── forest/
│   ├── mapper/
│   ├── service/
│   └── ...
│
└── ...
```

主要行为测试重点：

- 基础数据查询。
- 车辆轨迹。
- 收费流水。
- 门架和收费站数据。
- 车辆信息。
- 实时和历史轨迹。
- 大数据量查询。
- ES 查询和同步。
- Redis 缓存。
- Kafka / Pulsar 消息。
- 定时任务。
- 数据导出。
- V3 组合查询和异步导出。

## 2.2 Java Controller 实际业务分类

当前可见的主要 Controller 包括：

| 业务分类     | 主要 Controller                                              |
| ------------ | ------------------------------------------------------------ |
| 基础设施数据 | `DwdLcztFwqjcxxController`、`DwdLcztSfsjcxxController`、`DwdLcztSfzjcxxController` |
| 收费数据     | `OdsLwzxsfsjFeeGantryFusion01Controller`、`OdsLwzxsfsjFeeRecords01Controller`、`OdsLwzxsfsjFeeStationEnter01Controller`、`OdsLwzxsfsjFeeStationExit01Controller` |
| 快照和数据流 | `OdsRtSzdnSnapshotFlowAddcodeController`、`OdsRtSzdnSnapshotFlowProvcaptureAddcodeController`、`OdsRtSzdnSnapshotFlowStationcaptureAddcodeController` |
| 基础字典     | `OdsSzdnGantryController`、`OdsSzdnSectionController`、`OdsSzdnTollController`、`OdsYhglVBaseOrgController` |
| 轨迹         | `ZdataTrailTracksController`                                 |
| 大数据查询   | `LargeScaleQueryController`、`ProgressiveQueryController`、`UnifiedQueryController` |
| 系统工具     | `SysUtilController`、`SysTestController`                     |
| V3 业务      | `TrafficQueryV3Controller`、`ExportV3Controller`、`BigScreenStatsV3Controller`、`BigScreenWarningV3Controller`、`TrafficAdminV3Controller` |

Controller 不是完整的测试范围。每个接口必须继续追踪 Service、Mapper、XML、Redis、ES 和消息组件。

## 2.3 数据访问结构

Java 侧实际存在：

```
Controller
    |
    v
Service
    |
    v
Mapper Interface
    |
    v
Mapper XML
    |
    v
GaussDB / PostgreSQL 协议数据库
```

涉及的实际文件：

```
pro-business-api/src/main/java/com/ruoyi/base/
├── mapper/
├── mapper/xml/
├── service/
├── service/impl/
└── domain/
```

测试基准必须把 SQL 行为纳入测试。

不能只测试 Controller 的 JSON 输出，而忽略：

- SQL 条件。
- Schema。
- 表名。
- 动态 SQL。
- 排序字段。
- 分页方式。
- 空值判断。
- 时间范围。
- 多表关联。
- 聚合计算。
- 数据库字段类型转换。

特别注意：仓库中的 Python 兼容性文档记录过 Schema 丢失导致查询结果从 Java 的 10 行变成 Python 的 0 行的实际问题。

这说明数据库 Schema 和 `search_path` 必须成为正式测试维度，不能只比较接口结构。

# 3. 必须纳入基准的真实技术行为

## 3.1 统一响应结构

Java 代码中并非只有一种响应格式。

已发现的公共响应类型包括：

### Result

```
pro-base-common/.../config/base/Result.java
```

核心字段：

```
{
  "success": true,
  "message": "成功",
  "code": 200,
  "result": {},
  "timestamp": 0
}
```

### TableDataInfo

```
pro-base-common/.../core/page/TableDataInfo.java
```

核心字段：

```
{
  "total": 0,
  "rows": [],
  "code": 0,
  "msg": ""
}
```

### 其他实际返回类型

- `AjaxResult`
- `TableDataInfo`
- `Result`
- `Map<String,Object>`
- `List<T>`
- 裸实体对象
- 空响应
- 文件响应

因此必须建立逐端点的响应信封登记表。

```
endpoint:
  id: API-BASE-001
  method: GET
  path: /base/gantry/list

response:
  kind: table_data_info

  requiredFields:
    - total
    - rows
    - code
    - msg

  nullableFields: []

  arrayFields:
    - rows
```

注意：以上是格式示例。正式字段和响应类型必须从真实 Java Controller 和运行响应中提取。

禁止为所有接口统一套用 `{code,message,data}`。

## 3.2 参数绑定和类型转换

必须把 Java Spring 参数绑定行为作为独立测试域。

例如：

- Integer 参数传入日期字符串。
- Long 参数超出范围。
- 空字符串。
- 参数缺失。
- null。
- 非法 JSON。
- 路径变量类型转换。
- Query 参数类型转换。
- Body 字段类型不匹配。

历史 Go 对拍记录已经暴露过一个典型差异：

Java 对 Integer 参数传入非法时间字符串返回 HTTP 400，而 Go 侧静默忽略后返回 HTTP 200。

这类差异不是简单的业务结果差异，而是 HTTP 参数绑定契约差异。

正式测试必须比较：

```
HTTP status
错误响应体
错误字段
参数是否被忽略
是否进入业务方法
是否产生下游调用
是否产生数据副作用
```

## 3.3 分页和排序

实际 Mapper 查询大量依赖 XML。

必须针对每类列表接口测试：

- 默认 pageNum。
- 默认 pageSize。
- pageNum=0。
- pageNum<0。
- pageSize=0。
- pageSize=1。
- 超大 pageSize。
- 超大页码。
- 排序字段缺失。
- 非法排序字段。
- 升序。
- 降序。
- 相同排序值。
- null 排序字段。
- 无 ORDER BY 时的行为。
- 总数和实际记录数。

不能只比较 `total`。

必须对齐真实业务主键后比较每一条记录。

对于 SQL 未指定排序的列表，不能默认把 Java 的偶然返回顺序当成稳定契约。应将其标记为：

- 顺序不保证。
- 按业务主键比较。
- 或者在业务确认后明确排序规则。

## 3.4 日期和时间

重点检查：

- `DateUtils`
- Mapper XML 中的日期条件。
- Java `Date` / `LocalDateTime`。
- JSON 日期格式注解。
- ES 时间字段。
- 时间戳转换。
- 起止时间包含规则。

必须固定：

```
datetime:
  timezone: Asia/Shanghai
  timestampUnit: milliseconds
  precision: milliseconds

  interval:
    startInclusive: true
    endInclusive: true

  serialization:
    format: "由实际接口确认"
```

不得直接假设所有接口均使用相同时间格式。

## 3.5 Redis 行为

实际 Redis 配置存在多种序列化路径。

`RedisConfiguration.java` 中：

- RedisTemplate 使用 String Key 序列化。
- Value 使用 `FastJson2JsonRedisSerializer`。
- Hash Key 使用 String 序列化。
- Hash Value 使用 FastJSON 序列化。
- CacheManager 使用 `GenericJackson2JsonRedisSerializer`。
- 默认缓存 TTL 为 1 小时。
- 还存在 Lua 限流脚本。

因此 Redis 测试不能只做简单的字符串读写。

必须区分：

| Redis 使用方式      | 测试重点                  |
| ------------------- | ------------------------- |
| RedisTemplate       | Key / Value 序列化        |
| Hash                | Hash Key / Hash Value     |
| CacheManager        | Jackson 序列化和 TTL      |
| Lua 限流            | 计数、过期和边界          |
| 自定义 Redis 客户端 | 连接、异常和降级          |
| 业务缓存            | Key、Value、TTL、失效行为 |

跨语言兼容必须特别验证：

1. Java 写入，Python 读取。
2. Python 写入，Java 读取。
3. Java 写入，Go 读取。
4. Go 写入，Java 读取。
5. 多语言共享同一 Redis Key 时的覆盖行为。
6. FastJSON `@type` 等类型信息处理。
7. Decimal、日期、集合和实体对象的序列化。

不要将测试环境中不同语言使用不同 Redis DB 的隔离方案误认为生产共享缓存已经兼容。

隔离 DB 可以避免测试相互污染，但不能证明跨语言共享 Redis 数据安全。

## 3.6 ES 行为

源码中存在：

- `ElasticsearchQueryService`
- `EsIndexManageService`
- `GaussEsConsistencyService`
- `LargeScaleQueryService`
- V3 查询和索引管理逻辑。

必须测试：

- 索引存在。
- 索引不存在。
- 索引为空。
- 查询超时。
- ES 连接失败。
- 字段映射不同。
- 时间字段类型不同。
- `search_after`。
- PIT。
- 深分页。
- 查询总数。
- ES 与数据库回退策略。
- 索引同步和一致性。

**不能默认 ES 不存在，也不能默认所有查询都只走 GaussDB。**

应按实际配置和接口逻辑区分：

- ES 优先。
- GaussDB 优先。
- 双数据源。
- ES 故障回退。
- 不允许回退。

例如 `TrafficQueryV3Controller` 明确说明 ES 故障时不回退 GaussDB，这必须作为业务行为测试，而不是由测试框架自行假设。

## 3.7 Kafka、Pulsar 和 Flink

根 POM 中存在 Kafka、Pulsar、Flink 相关依赖，业务源码中也能看到：

- Kafka Producer。
- Pulsar Producer / Consumer。
- Flink 作业。
- 多源数据流转。
- 同步服务。
- 消息记录 Mapper。
- Debezium 相关逻辑。

这些不能仅靠 HTTP Mock 覆盖。

必须增加独立消息行为测试：

| 测试项     | 验证内容                   |
| ---------- | -------------------------- |
| 消息生产   | Topic、Key、Payload        |
| 消息消费   | 消费结果                   |
| 消息顺序   | 是否有顺序要求             |
| 重复消息   | 幂等性                     |
| 消费失败   | 重试                       |
| 死信       | 是否正确进入死信路径       |
| 消费位点   | 是否正确提交               |
| 消息格式   | JSON 字段和类型            |
| 时间字段   | 时区和精度                 |
| 连接失败   | 服务降级                   |
| Flink 状态 | Checkpoint、恢复和状态 TTL |

消息测试需要使用独立 Topic、Consumer Group 和可重置数据。

不得使用生产 Topic 执行迁移测试。

# 4. 现有测试资产的复用和整改

## 4.1 现有资产目录

正式建设前，优先保留以下路径：

```
scripts/v3/ops/parity/
car-monit-api-go/docs/parity-2026-11-02/
car-monit-api-python/tests/
car-monit-api-python/tools/
car-monit-api-python/docs/
car-monit-api-cpp/contracts/
.github/workflows/
```

## 4.2 现有 API 端点清单

当前已有：

```
scripts/v3/ops/parity/endpoints/
├── api.txt
├── api-full.txt
└── api-read-only.txt
```

这些文件应该继续作为端点发现和执行范围的来源。

但它们不能成为最终唯一的测试规范。

原因：

- 主要以路径字符串为单位。
- 不能充分描述 HTTP Method。
- 不能完整描述请求 Body。
- 不能描述参数类型。
- 不能描述预期响应。
- 不能描述依赖状态。
- 不能描述副作用。
- 不能完整区分只读和有副作用的接口。

应将它们转换为统一端点清单。

## 4.3 现有 Java/Go 对拍数据

已有：

```
car-monit-api-go/docs/parity-2026-11-02/
├── 00_基线环境与校验口径.md
├── 01_路由清单对比.md
├── 02_差分实测结果.md
├── 03_代码语义校验.md
├── 04_问题清单与修复建议.md
├── 05_修复记录与回归验证.md
├── ...
└── raw/
```

其中包含：

- Java 原始 HTTP 响应。
- Go 原始 HTTP 响应。
- 分页边界用例。
- 过滤条件用例。
- 空值和非法参数用例。
- 404 / 405。
- 导出探测。
- Redis 相关端点。
- 差异分析和修复记录。

这是非常重要的历史行为证据。

但正式纳入基准前必须重新审核：

1. 样本是否来自当前 Java 版本。
2. 请求是否使用有效参数。
3. 数据库是否被其他进程修改。
4. 是否使用相同数据集。
5. 是否有生产敏感数据。
6. 是否存在截断。
7. Java 自身是否稳定。
8. 测试结果是否有完整请求和响应。

原始证据保留，不允许覆盖。

## 4.4 现有 C++ 路由黄金文件

当前：

```
car-monit-api-cpp/contracts/
├── README.md
├── endpoints.golden.json
└── samples.json
```

该目录目前主要记录路由和响应类型。

它适合作为新规范中的端点资产来源，但不能直接当作完整行为基准。

应将它的端点数据迁移或同步到统一的根级契约目录。

## 4.5 现有 Python 测试

当前 Python 项目已经有：

```
car-monit-api-python/tests/
├── test_check_secrets.py
├── test_phase2a.py
├── test_phase2b.py
├── test_phase2c.py
├── test_phase2d.py
├── test_phase2e.py
├── test_v2_p0.py
├── test_v2_p1.py
├── test_v2_p2.py
├── test_v3_alignment.py
│
└── business/
    ├── test_integration_db.py
    ├── test_integration_es.py
    ├── test_integration_kafka.py
    ├── test_integration_redis.py
    ├── test_sql_golden.py
    └── ...
```

这些测试继续保留。

但必须区分：

- Python 单元测试：验证 Python 内部实现。
- Python 集成测试：验证 Python 与真实中间件。
- 语言无关行为测试：验证所有语言对外行为一致。

第三类测试必须独立于 Python pytest 实现。

# 5. 现有对拍工具的不足和必须整改项

## 5.1 `parity_probe.py`

现有功能：

- 启动服务。
- 等待 TCP 端口。
- 访问端点。
- 采集 HTTP 状态码。
- 采集响应字节数。
- 采集响应耗时。
- 计算 SHA256。
- 保存响应体。
- 采集进程 RSS。
- 检测两次请求是否稳定。

当前不足：

1. 主要通过端点文本文件执行 GET 请求。
2. 无法完整表达 POST / PUT / DELETE 的请求体。
3. 不能统一初始化数据库和 Redis。
4. 不记录完整的下游调用。
5. 不采集 Redis 写入副作用。
6. 响应体保存长度有限。
7. TCP 端口打开不能证明应用业务已就绪。
8. 不能证明 Java 基准数据没有被后台任务修改。

整改：

- 保留现有进程启动和资源采集能力。
- 新增统一 HTTP 请求描述。
- 增加请求 Body、Headers、Query、超时配置。
- 增加完整响应保存。
- 增加应用健康检查。
- 增加数据库和 Redis 前置状态校验。
- 增加副作用采集。
- 增加执行环境 Manifest。

## 5.2 `parity_compare.py`

现有脚本使用全局字段集合：

```
VOLATILE = {
    "timestamp",
    "time",
    "requestId",
    "traceId",
    "token",
    "expireTime",
    "serverTime",
    "now",
    "cost",
    "duration",
    "date",
    "createTime",
    "updateTime"
}
```

这类全局字段过滤存在严重问题：

- `createTime` 可能是业务字段。
- `date` 可能是查询条件对应的核心业务值。
- `updateTime` 可能影响状态判断。
- `expireTime` 可能直接关系到 Token 和缓存有效期。

不能仅凭字段名称就全局忽略。

整改为 JSONPath 级别的归一化：

```
normalization:
  ignorePaths:
    - "$.traceId"
    - "$.requestId"

  datetime:
    paths:
      - "$.data.createTime"
    precision: milliseconds
    timezone: Asia/Shanghai

  unorderedArrays:
    - "$.data.tags"
```

只有明确批准的字段才能忽略。

另一个重要问题：

当前脚本即使存在差异，也会输出完整报告并以 `sys.exit(0)` 退出。

这意味着报告生成成功不等于测试通过。

必须新增严格门禁：

```
DIFF       -> 非零退出
MISSING    -> 非零退出
BLOCK      -> 非零退出
UNSTABLE   -> 不得视为通过
APPROVED   -> 根据审批状态决定
```

报告生成与 CI 通过状态必须分开。

## 5.3 `compare-json-structure.py`

该脚本主要检查 JSON 结构和 `code` 字段。

它不能证明业务行为一致。

存在以下限制：

- 标量值不参与结构比较。
- 标量类型差异不一定被识别。
- 数组只检查首个元素的结构。
- 空数组与非空数组的结构判断可能相同。
- 不比较完整业务值。
- 不验证数据库副作用。
- 不验证 Redis 副作用。
- 不验证下游调用。

保留其结构检查用途，但必须增加完整值比较和副作用比较。

## 5.4 不稳定接口

已有工具能够检测同一接口两次请求响应不同。

这一能力应该保留并升级。

但不能简单地将 `NONDET` 当成通过。

正确流程：

```
执行 Java 请求
    |
    v
再次执行 Java 请求
    |
    v
比较 Java 自身
    |
    +---- 一致 ----> 生成稳定基准
    |
    +---- 不一致 --> 检查数据库、缓存、时间、随机数、后台任务
                         |
                         v
                    建立确定性测试环境
                         |
                         v
                    重新采集基准
```

无法消除的非确定行为必须明确标记为 `UNSTABLE`，不能计入通过率。

# 6. 新的总体架构

不再建设一套完全独立于现有项目的新系统。

推荐采用：

**统一行为资产 + 多语言执行适配器 + 统一差异比较器。**

```
                    行为基准仓库
              contracts/behavior/
                         |
          +--------------+--------------+
          |              |              |
          v              v              v
       API契约        固定数据        预期行为
          |              |              |
          +--------------+--------------+
                         |
                         v
                  统一测试执行器
                         |
       +-----------------+-----------------+
       |                 |                 |
       v                 v                 v
   Java Adapter      Python Adapter     Go Adapter
       |                 |                 |
       v                 v                 v
   Java API          Python API          Go API
       |                 |                 |
       +-----------------+-----------------+
                         |
                         v
                   观测采集层
                         |
       +-----------------+------------------+
       |                 |                  |
       v                 v                  v
    HTTP响应          数据库状态          Redis状态
       |                 |                  |
       +-----------------+------------------+
                         |
       +-----------------+------------------+
       |                 |                  |
       v                 v                  v
   ES状态            MQ事件             文件导出
       |                 |                  |
       +-----------------+------------------+
                         |
                         v
                   统一差异比较器
                         |
                         v
                   统一报告和门禁
```

# 7. 统一行为测试资产目录

建议在 `car-monit-api` 根目录新增：

```
contracts/
└── behavior/
    ├── README.md
    ├── VERSION
    ├── CHANGELOG.md
    │
    ├── manifest/
    │   ├── endpoints.yaml
    │   ├── modules.yaml
    │   ├── dependencies.yaml
    │   └── coverage.yaml
    │
    ├── schemas/
    │   ├── endpoint.schema.json
    │   ├── testcase.schema.json
    │   ├── fixture.schema.json
    │   ├── baseline.schema.json
    │   └── result.schema.json
    │
    ├── specs/
    │   ├── routing/
    │   ├── response-envelope/
    │   ├── parameter-binding/
    │   ├── validation/
    │   ├── pagination/
    │   ├── sorting/
    │   ├── datetime/
    │   ├── business-query/
    │   ├── large-scale-query/
    │   ├── redis/
    │   ├── es/
    │   ├── kafka/
    │   ├── pulsar/
    │   ├── export/
    │   ├── error-handling/
    │   └── concurrency/
    │
    ├── fixtures/
    │   ├── requests/
    │   ├── database/
    │   ├── redis/
    │   ├── es/
    │   ├── kafka/
    │   ├── pulsar/
    │   └── files/
    │
    ├── baselines/
    │   ├── java/
    │   │   ├── manifest.json
    │   │   ├── raw/
    │   │   └── normalized/
    │   └── approved/
    │
    ├── normalization/
    │   ├── http.yaml
    │   ├── json.yaml
    │   ├── datetime.yaml
    │   ├── numeric.yaml
    │   └── binary-files.yaml
    │
    └── decisions/
        ├── known-bugs.yaml
        ├── approved-differences.yaml
        └── unresolved.yaml
```

执行器继续使用已有工具：

```
scripts/v3/ops/parity/
```

逐步演进为：

```
scripts/behavior/
├── inventory/
├── runner/
├── capture/
├── compare/
├── normalize/
├── fixtures/
├── adapters/
└── report/
```

Python 的 pytest、Go 的 testing、C++ 的 CTest 继续用于语言内部测试，不作为统一测试资产的唯一执行入口。

# 8. 端点统一清单

## 8.1 端点清单结构

必须同时包含：

- 唯一端点 ID。
- HTTP Method。
- Path。
- 参数定义。
- 请求 Body。
- 响应类型。
- 依赖。
- 副作用。
- 测试优先级。
- 是否允许生产环境访问。

示例：

```
id: API-TRAFFIC-001

domain: traffic-query

source:
  controller: TrafficQueryV3Controller
  method: list

http:
  method: POST
  path: /api/v3/traffic/list

request:
  contentType: application/json

  bodySchema:
    type: object
    required:
      - table
      - startTime
      - endTime

response:
  kind: json-object
  requiredFields:
    - code
    - message
    - rows
    - total

dependencies:
  - gaussdb
  - elasticsearch

sideEffects:
  databaseWrite: false
  redisWrite: false
  esWrite: false
  mqPublish: false

test:
  priority: P0
  mode:
    - isolated
    - integration
```

注意：

这只是端点资产格式示例。实际请求字段、响应字段和依赖必须由 Java 源码、Mapper XML 和真实运行结果生成。

## 8.2 路由生成规则

复用现有：

```
car-monit-api-python/tools/gen_routes.py
car-monit-api-python/tools/check_routes.py
```

新增统一端点生成器：

```
behavior inventory --source java
behavior inventory --source python
behavior inventory --source go
behavior inventory --source cpp
behavior inventory --compare
```

统一生成：

```
contracts/behavior/manifest/endpoints.yaml
```

端点差异必须区分：

- Java 有、其他语言没有。
- 其他语言有、Java 没有。
- Method 不一致。
- Path 不一致。
- Path 参数名称不一致。
- 请求参数不一致。
- 响应信封不一致。
- 仅内部诊断接口不同。

健康检查、Metrics、调试和管理端点不应混入业务 API 覆盖率。

# 9. 测试用例设计

## 9.1 测试用例格式

```
id: API-TRAFFIC-001-001

name: 交通流水查询正常路径

domain: traffic-query

priority: P0

tags:
  - api
  - query
  - es
  - pagination

request:
  method: POST
  path: /api/v3/traffic/list

  headers:
    Content-Type: application/json

  body:
    table: snapshot
    startTime: "2025-06-01"
    endTime: "2025-06-02"
    pageSize: 20

fixtures:
  database: traffic-query-seed-v1
  redis: empty
  elasticsearch: traffic-index-v1

assertions:
  http:
    status: 200

  json:
    strictTypes: true
    strictMissingFields: true

    equals:
      $.code: 200

    paths:
      $.rows:
        type: array

      $.total:
        type: integer

  sideEffects:
    databaseWrite: false
    redisWrite: false
    esWrite: false

metadata:
  baselineVersion: 1.0.0
  owner: ""
  requirementRef: ""
```

## 9.2 测试场景分类

第一批测试必须覆盖：

| 测试域   | 核心内容                                     | 优先级 |
| -------- | -------------------------------------------- | ------ |
| 路由     | Method、Path、404、405                       | P0     |
| 响应信封 | AjaxResult、TableDataInfo、Result、Map、List | P0     |
| 参数绑定 | 类型、缺失、空值、非法值                     | P0     |
| 分页     | 默认、边界、翻页、总数                       | P0     |
| 排序     | 排序字段、顺序稳定性                         | P0     |
| 日期     | 时区、精度、边界                             | P0     |
| 数据库   | Schema、SQL、null、聚合                      | P0     |
| Redis    | Key、Value、TTL、序列化                      | P0     |
| ES       | 索引、PIT、search_after、异常                | P0     |
| 权限     | 内部 Token、匿名接口、访问边界               | P0     |
| 导出     | 异步任务、状态、文件内容                     | P0/P1  |
| Kafka    | 生产、消费、幂等                             | P1     |
| Pulsar   | 生产、消费、重试                             | P1     |
| Flink    | 状态、Checkpoint、恢复                       | P1     |
| 并发     | 并发请求、竞争条件                           | P1     |
| 性能     | 吞吐、延迟、资源                             | P1     |

# 10. 数据库测试基准

## 10.1 固定数据集

数据库测试必须使用固定 Seed。

至少准备：

```
fixtures/database/
├── schema/
├── seed/
│   ├── base-dictionary.sql
│   ├── fee-records.sql
│   ├── snapshot-flow.sql
│   ├── vehicle-tracks.sql
│   └── organization.sql
│
├── expected/
│   ├── query-results/
│   └── aggregate-results/
│
└── manifest.yaml
```

数据必须覆盖：

- 0 条数据。
- 1 条数据。
- 多条数据。
- 重复业务键。
- null 字段。
- 时间边界。
- 跨月。
- 跨年。
- 不同 Schema。
- 大数据量。
- 分区表。
- 分页边界。

## 10.2 Schema 验证

必须检查：

```
SELECT schema_name
FROM information_schema.schemata
ORDER BY schema_name;
```

业务查询涉及的 Schema 必须明确记录。

不能仅验证数据库连接成功。

必须验证：

- Schema 存在。
- 表存在。
- 字段存在。
- 字段类型正确。
- 主键正确。
- 分区正确。
- 查询实际访问目标 Schema。

## 10.3 SQL Golden Test

保留现有：

```
car-monit-api-python/tests/business/test_sql_golden.py
```

并将 SQL 相关的正式预期结果提升到语言无关目录。

SQL 文本本身不要求不同语言完全一致，但必须保证：

- 过滤条件语义一致。
- 查询结果一致。
- 排序语义一致。
- 分页语义一致。
- 聚合结果一致。
- null 处理一致。
- 数据范围一致。

## 10.4 业务主键对齐

不能通过数组下标比较数据库结果。

建议：

```
comparison:
  collection:
    path: $.rows

  identity:
    fields:
      - bigId

  order:
    significant: false
```

如果接口本身承诺排序，则必须按照业务排序规则比较。

如果不承诺排序，则按主键对齐后比较记录内容。

# 11. Redis 跨语言测试

必须建立专门的 Redis 互操作测试。

目录：

```
specs/redis/
├── string.yaml
├── hash.yaml
├── list.yaml
├── set.yaml
├── object-serialization.yaml
├── ttl.yaml
├── cache-manager.yaml
├── rate-limit.yaml
└── cross-language.yaml
```

跨语言测试矩阵：

| 写入方 | 读取方 | 是否必须 |
| ------ | ------ | -------- |
| Java   | Python | 必须     |
| Python | Java   | 必须     |
| Java   | Go     | 必须     |
| Go     | Java   | 必须     |
| Python | Go     | 后续     |
| Go     | Python | 后续     |

对每种数据结构测试：

- Key。
- Value。
- 字节内容。
- JSON 格式。
- 类型信息。
- TTL。
- 过期行为。
- 删除行为。
- 并发修改。
- 读取异常。

对于 FastJSON 和 Jackson 两种序列化器，必须分别建立基准。

不能用一个“Redis JSON 兼容”测试代替全部行为。

# 12. ES、Kafka、Pulsar 和 Flink 测试

## 12.1 ES

固定：

- ES 版本。
- Index Mapping。
- Analyzer。
- 测试数据。
- 查询参数。
- PIT 生命周期。
- search_after 游标。

测试重点：

```
索引存在
索引不存在
索引为空
查询成功
查询超时
连接失败
映射错误
PIT 创建
PIT 关闭
search_after
深分页
总数
回退策略
```

## 12.2 Kafka / Pulsar

每轮测试使用独立 Topic 和 Consumer Group。

记录：

- Message Key。
- Payload。
- Headers。
- 时间戳。
- 消费结果。
- 消费次数。
- Offset。
- 重试次数。
- 死信记录。

对于异步消息，不以“HTTP 返回 200”作为测试通过条件。

必须等待业务事件达到预期状态，或等待明确的超时。

## 12.3 Flink

Flink 测试应独立成套：

```
specs/flink/
├── event-schema.yaml
├── event-order.yaml
├── duplicate-event.yaml
├── checkpoint.yaml
├── restart-recovery.yaml
├── state-ttl.yaml
└── output-consistency.yaml
```

重点验证：

- 相同输入是否产生相同输出。
- 重复输入是否产生重复数据。
- 故障恢复后是否丢失数据。
- Checkpoint 是否有效。
- 状态 TTL 是否一致。
- 消息顺序是否影响业务结果。

# 13. 异步任务和导出行为

V3 `ExportV3Controller` 的行为包括：

- `GET /api/v3/export/capabilities`
- `POST /api/v3/export/display`
- `POST /api/v3/export/full`
- `GET /api/v3/export/status/{taskId}`
- `POST /api/v3/export/cancel/{taskId}`

这类接口不能只测一次提交请求。

必须设计状态机测试：

```
CREATED
   |
   v
QUEUED
   |
   v
RUNNING
   |
   +------> SUCCESS
   |
   +------> FAILED
   |
   +------> CANCELLED
```

以上状态名称是测试模型示意，实际状态值必须以 Java `ExportTask` 和 `ExportTaskService` 为准。

必须测试：

- 正常提交。
- 参数非法。
- 任务不存在。
- 查询任务状态。
- 重复取消。
- 运行中取消。
- 成功后取消。
- 失败后查询。
- 文件生成。
- 文件下载。
- 文件内容。
- 文件权限。
- 文件路径泄漏。
- 任务过期。
- 任务清理。

特别验证：

Java `ExportV3Controller` 的 `publicView()` 会移除 `filePath`。

Python 和其他语言也必须保证不会把服务器绝对路径泄漏给客户端。

# 14. 结果采集与比较

## 14.1 采集内容

每次执行至少保存：

```
result/
├── manifest.json
├── request/
├── response/
├── database/
├── redis/
├── es/
├── kafka/
├── pulsar/
├── exports/
├── performance/
└── logs/
```

## 14.2 HTTP 比较

比较：

- HTTP 状态码。
- Content-Type。
- Content-Disposition。
- Header。
- JSON 字段。
- 字段类型。
- 字段值。
- null。
- 缺失字段。
- 数组长度。
- 数组顺序。
- 文件逻辑内容。

## 14.3 JSON 严格规则

默认：

| 项目            | 规则             |
| --------------- | ---------------- |
| Object 字段顺序 | 忽略             |
| 字段缺失        | 严格区分         |
| null            | 严格比较         |
| 空字符串        | 严格比较         |
| 空数组          | 严格比较         |
| 整数和浮点数    | 严格区分         |
| 数值精度        | 按业务规则       |
| 数组顺序        | 默认敏感         |
| 时间            | 明确时区和精度   |
| 随机字段        | 只允许路径级忽略 |

不能再使用全局字段名称黑名单。

## 14.4 文件比较

XLSX、CSV 等导出文件不建议直接比较二进制 SHA256。

应该比较：

- Sheet 名称。
- 列名。
- 列顺序。
- 行数。
- 单元格值。
- 日期格式。
- 数值精度。
- 字符编码。
- 文件名规则。

同时保存原始文件 Hash，用于确认文件是否发生变化。

# 15. 确定性测试环境

这是整个项目能否形成可信基准的关键。

## 15.1 测试环境必须固定

```
Java
Python
Go
    |
    v
相同版本的测试依赖
    |
    +---- 独立 GaussDB / PostgreSQL 兼容测试库
    |
    +---- 独立 Redis
    |
    +---- 独立 ES
    |
    +---- 独立 Kafka
    |
    +---- 独立 Pulsar
    |
    v
固定 Seed
```

每个被测语言执行前，必须恢复相同的数据初始状态。

## 15.2 不能共用可变测试状态

对于写接口：

```
Java 测试
   |
   v
独立 DB / Redis / MQ
   |
   v
采集结果

恢复初始状态

Python 测试
   |
   v
独立 DB / Redis / MQ
   |
   v
采集结果
```

禁止 Java 测试先写入数据，Python 再直接使用被 Java 修改后的状态作为对比条件。

## 15.3 时间和随机数

建议增加测试环境能力：

- 固定业务时间。
- 固定测试数据 ID。
- 固定随机种子。
- 固定外部服务响应。
- 固定数据库初始状态。
- 禁用非必要定时任务。
- 禁止测试过程中后台任务修改固定数据。

不能为了可重复性而修改生产业务逻辑。

可以通过测试配置、依赖适配和数据隔离实现。

# 16. 基准可信度与版本治理

## 16.1 Java 基准不是业务正确性的绝对标准

每个测试行为必须分为：

| 状态            | 含义               |
| --------------- | ------------------ |
| APPROVED        | 已确认应保持的行为 |
| KNOWN_BUG       | 已确认的历史缺陷   |
| APPROVED_CHANGE | 已批准的行为变化   |
| UNRESOLVED      | 尚未确定           |
| UNSTABLE        | Java 自身不可重复  |

只有 `APPROVED` 可以作为严格兼容性验收依据。

`KNOWN_BUG` 必须明确：

- 迁移时兼容。
- 迁移时修复。
- 后续版本修复。

不能默默选择。

## 16.2 正式基准目录

```
baselines/
├── java/
│   ├── raw/
│   └── manifest.json
│
└── approved/
    ├── api/
    ├── database/
    ├── redis/
    ├── es/
    ├── mq/
    └── exports/
```

原始数据和归一化数据必须分开保存。

## 16.3 基准更新规则

禁止自动覆盖正式基准。

更新流程：

```
采集新结果
    |
    v
与正式基准比较
    |
    v
生成差异
    |
    v
业务和技术审核
    |
    v
批准或拒绝
    |
    v
更新版本
```

每次基准更新必须记录：

- 原版本。
- 新版本。
- 变更原因。
- 变更端点。
- 预期行为变化。
- 业务负责人。
- 技术负责人。
- 审核时间。

# 17. 测试执行器和命令

## 17.1 统一命令接口

建议最终提供：

```
# 检查测试资产
behavior validate

# 扫描 Java 路由和依赖
behavior inventory --target java

# 扫描 Python
behavior inventory --target python

# 对比路由
behavior inventory diff

# 采集 Java 原始基准
behavior capture --target java

# 生成候选基准
behavior baseline candidate --target java

# 审核基准
behavior baseline review

# 执行 P0 测试
behavior run --target java --profile p0

# 执行 Python
behavior run --target python --profile p0

# 比较
behavior compare --baseline java --candidate python

# 执行数据库测试
behavior run --target python --profile database

# 执行 Redis 互操作测试
behavior run --profile redis-cross-language

# 执行 ES 测试
behavior run --profile es

# 执行 MQ 测试
behavior run --profile messaging

# 生成报告
behavior report --format html
```

这些是目标命令规范，不代表当前仓库已经实现了 `behavior` CLI。

## 17.2 执行器技术要求

执行器可以使用 Python 实现，但必须满足：

- 测试资产不依赖 Python 语法。
- 不依赖 pytest 专有 Fixture。
- 不读取被测服务内部变量。
- 通过统一 HTTP 和依赖观测接口执行。
- 支持多种被测语言。
- 结果采用标准 JSON。
- 可在 CI 中执行。
- 具备严格退出码。

Python 执行器的实现语言不影响测试资产的语言无关性。

# 18. CI/CD 门禁

建议分成五类流水线：

| 流水线       | 内容                   | 频率         |
| ------------ | ---------------------- | ------------ |
| Contract     | Schema、路由、响应结构 | 每次 PR      |
| Behavior     | P0 API 行为            | 每次 PR      |
| Integration  | DB、Redis、ES、MQ      | 每日或发布前 |
| Differential | Java 与候选语言对拍    | 每次迁移变更 |
| Performance  | 压力和资源对比         | 定期及发布前 |

已有 workflow 应复用：

```
.github/workflows/
├── _java.yml
├── _python.yml
├── crosslang-full-parity-cloud.yml
├── parity-verify-cloud.yml
└── readonly-parity-cloud.yml
```

但必须修正门禁逻辑：

- 报告生成成功不等于测试成功。
- `NONDET` 不得计为通过。
- `DIFF` 必须返回失败。
- `MISSING` 必须返回失败。
- 未审批差异必须阻断发布。
- 只有审批通过的行为变更才能放行。

每条流水线必须上传：

- 原始请求。
- 原始响应。
- 归一化结果。
- 差异报告。
- 环境 Manifest。
- 日志。
- 测试数据版本。

# 19. 差异等级

| 等级 | 含义                 | 发布策略     |
| ---- | -------------------- | ------------ |
| A    | 行为完全一致         | 通过         |
| B    | 已批准的技术实现差异 | 可通过       |
| C    | 业务行为差异         | 必须审核     |
| D    | 严重不兼容           | 阻断         |
| U    | 基准不稳定或证据不足 | 不得判定通过 |

D 级包括：

- 数据丢失。
- 数据重复。
- 金额计算错误。
- 时间范围错误。
- 越权访问。
- Redis 跨语言反序列化失败。
- ES 查询结果错误。
- 消息丢失。
- 消费重复造成错误副作用。
- 导出文件缺失。
- 敏感信息泄漏。

U 级包括：

- Java 自身返回结果不稳定。
- 测试数据被后台任务修改。
- 测试环境不一致。
- 结果文件被截断。
- 数据库状态不明。
- 下游服务状态不明。

U 级不能通过扩大忽略规则降级成 A 级。

# 20. 实施优先级

不建议一开始就覆盖 Kafka、Pulsar、Flink 和所有大数据查询。

先建立可信的核心基准。

## 第一阶段：盘点和资产整合

交付：

- Java Controller 清单。
- Method / Path 清单。
- DTO 和参数清单。
- 响应信封清单。
- Mapper 和 XML 清单。
- Redis 使用清单。
- ES 使用清单。
- MQ 使用清单。
- 已有测试资产索引。

必须先确认每条接口是否有真实请求样本。

## 第二阶段：统一 HTTP 行为基准

重点：

- 路由。
- HTTP Method。
- 参数绑定。
- 响应结构。
- 错误处理。
- 分页。
- 排序。
- 时间。
- 业务值。

把 Go 对拍历史数据和 Python 对拍数据中可信的部分转成正式测试资产。

## 第三阶段：数据库和 Redis

重点：

- 固定数据库 Seed。
- Schema。
- SQL 结果。
- Redis Key。
- Redis Value。
- Redis 序列化。
- TTL。
- Java / Python / Go 互操作。

## 第四阶段：ES 和异步任务

重点：

- ES 查询。
- PIT。
- search_after。
- 导出任务状态机。
- 文件结果。
- 失败和重试。

## 第五阶段：消息和性能

重点：

- Kafka。
- Pulsar。
- Flink。
- 并发。
- 性能。
- 故障恢复。

# 21. 第一批真实测试用例规划

根据当前 Java Controller 和历史对拍记录，建议优先建设：

| 测试编号 | 测试目标          | 主要验证             |
| -------- | ----------------- | -------------------- |
| API-001  | 基础表列表        | 默认分页和响应信封   |
| API-002  | 基础表详情        | 路径参数和不存在记录 |
| API-003  | listAll           | 裸数组结构           |
| API-004  | 收费记录列表      | 动态 SQL 过滤        |
| API-005  | 收费记录导出列表  | 导出数据和排序       |
| API-006  | 快照流水列表      | 大数据分页和 total   |
| API-007  | 车辆轨迹查询      | 时间和车辆过滤       |
| API-008  | 轨迹详情          | 主键和字段序列化     |
| API-009  | Unified Query     | 数据源参数和查询规则 |
| API-010  | Progressive Query | 分批查询行为         |
| API-011  | Large Scale Query | 大数据查询边界       |
| API-012  | ES 索引缺失       | 错误处理和回退策略   |
| API-013  | V3 Traffic Query  | PIT 和 search_after  |
| API-014  | V3 Export Submit  | 任务创建             |
| API-015  | V3 Export Status  | 任务状态             |
| API-016  | V3 Export Cancel  | 取消幂等             |
| API-017  | Redis Object      | FastJSON 序列化      |
| API-018  | Redis Cache       | Jackson 序列化       |
| API-019  | Redis TTL         | 过期行为             |
| API-020  | HTTP 参数异常     | 400 / 500 行为       |
| API-021  | 内部端点保护      | Token 和访问控制     |
| API-022  | Kafka 消息        | 消息格式和消费结果   |
| API-023  | Pulsar 消息       | 重试和幂等           |
| API-024  | 数据同步          | 同步结果和副作用     |
| API-025  | 大数据导出        | 文件内容和完整性     |

这些是首批测试任务编号，不代表已经全部实现或采集了真实基准。

# 22. 最终交付标准

正式版本至少包含：

## 资产

- 

  统一端点清单。

- 

  请求 Schema。

- 

  响应 Schema。

- 

  YAML 测试场景。

- 

  数据库 Seed。

- 

  Redis Fixture。

- 

  ES Fixture。

- 

  MQ Fixture。

- 

  Java 原始快照。

- 

  已审批正式基准。

- 

  归一化规则。

- 

  已知差异清单。

## 执行器

- 

  多语言 HTTP 执行。

- 

  依赖初始化。

- 

  数据库状态采集。

- 

  Redis 状态采集。

- 

  ES 状态采集。

- 

  MQ 事件采集。

- 

  文件内容比较。

- 

  JSON 严格比较。

- 

  差异定位。

- 

  严格 CI 退出码。

## 报告

- 

  路由覆盖报告。

- 

  HTTP 行为报告。

- 

  数据库一致性报告。

- 

  Redis 兼容报告。

- 

  ES 兼容报告。

- 

  MQ 行为报告。

- 

  导出文件报告。

- 

  性能对比报告。

- 

  未解决差异报告。

# 23. 给 AI 编程代理的实际执行指令

以下指令可以直接交给 OpenCode、Codex 或其他编程代理。

## 总任务

基于真实仓库 `kai-cn/car-monit-api`，建立生产级、语言无关的行为测试基准。

不得重新发明已有功能。

必须先分析并复用：

```
scripts/v3/ops/parity/
car-monit-api-go/docs/parity-2026-11-02/
car-monit-api-python/tests/
car-monit-api-python/tools/
car-monit-api-python/docs/
car-monit-api-cpp/contracts/
.github/workflows/
```

## 第一阶段：全面盘点

分析：

1. 根 Maven 多模块结构。
2. Java Controller。
3. Java Service。
4. Mapper Interface。
5. Mapper XML。
6. Domain / DTO。
7. Redis 配置和使用。
8. ES 配置和使用。
9. Kafka / Pulsar。
10. Flink。
11. 定时任务。
12. 导出功能。
13. Python 对应实现。
14. Go 对应实现。
15. 现有跨语言测试。
16. 现有 CI 工作流。

输出：

```
inventory/
├── controllers.yaml
├── endpoints.yaml
├── request-dto.yaml
├── response-envelope.yaml
├── mapper-sql.yaml
├── redis-usage.yaml
├── es-usage.yaml
├── messaging-usage.yaml
├── scheduler-usage.yaml
└── existing-tests.yaml
```

必须来自真实源码，不得虚构。

## 第二阶段：审查已有工具

重点审查：

- `parity_probe.py`
- `parity_compare.py`
- `compare-json-structure.py`
- `gen_routes.py`
- `check_routes.py`
- 现有 endpoint 文本清单。
- 现有 raw HTTP 记录。
- 现有 contracts golden 文件。

输出：

```
audit/
├── existing-assets.md
├── tool-limitations.md
├── baseline-trust-report.md
└── reuse-plan.md
```

禁止不经评估直接替换现有脚本。

## 第三阶段：建立统一测试资产

新增：

```
contracts/behavior/
```

必须实现：

- 端点 Schema。
- 测试用例 Schema。
- 请求和响应 Fixture。
- 数据库 Seed 管理。
- Redis Fixture。
- ES Fixture。
- MQ Fixture。
- 基准快照。
- 归一化配置。
- 基准审批记录。

## 第四阶段：Java 基准采集

使用 Java 原始实现作为参考。

必须：

- 固定测试环境。
- 固定数据库数据。
- 隔离 Redis。
- 隔离 ES。
- 隔离 MQ。
- 禁用非必要后台任务。
- 执行只读接口。
- 在隔离环境执行写接口。
- 保存原始响应。
- 保存副作用。
- 检查 Java 自身稳定性。

不允许把不稳定结果直接写入正式基准。

## 第五阶段：统一比较器

必须实现：

- HTTP 状态比较。
- JSON 字段比较。
- JSON 类型比较。
- null / 缺失比较。
- 数值精度比较。
- 日期时间比较。
- 数组顺序比较。
- 主键对齐。
- 数据库结果比较。
- Redis 状态比较。
- ES 查询结果比较。
- MQ 事件比较。
- 文件内容比较。

禁止使用全局易变字段黑名单。

所有归一化必须由外部配置控制。

## 第六阶段：迁移语言接入

至少接入：

- Java。
- Python。
- Go。

后续接入：

- C++。
- Rust。
- C#。
- Kotlin。

所有语言必须使用相同测试资产。

不得要求其他语言实现 Java 或 Python 的内部类。

## 第七阶段：CI 门禁

必须保证：

- 差异测试失败时非零退出。
- 缺少端点时非零退出。
- 未审批差异时阻断。
- 非确定性结果不得计为通过。
- 报告生成成功不能代替测试通过。
- 测试凭据不得落盘。
- 禁止连接生产环境。

## 最终交付

必须提交：

1. 完整测试资产目录。
2. Java 源码盘点结果。
3. 已有工具审计结果。
4. 第一批真实测试用例。
5. Java 基准采集器。
6. 多语言执行器。
7. 差异比较器。
8. Redis 跨语言测试。
9. 数据库测试。
10. CI 门禁。
11. 测试报告。
12. 完整使用文档。

不得只创建空目录或示例文件。

不得伪造测试执行结果。

如果 Java 环境、GaussDB、Redis、ES 或 MQ 不可用，必须明确列出阻塞项。

# 24. 最终架构决策

本项目应采用以下长期结构：

```
Java 原始实现
    |
    v
真实行为采集
    |
    v
统一行为基准
    |
    +------ Python
    |
    +------ Go
    |
    +------ C++
    |
    +------ Rust
    |
    +------ C#
    |
    +------ Kotlin
    |
    v
统一差异报告
    |
    v
迁移验收
```

最终原则：

1. Java 原始实现负责提供第一版行为证据。
2. 业务负责人负责确认哪些行为是正确契约。
3. 测试基准不依赖任何编程语言。
4. 各语言只需要适配统一执行协议。
5. 测试数据和依赖状态必须可重复。
6. HTTP 结果与数据库、Redis、ES、MQ 副作用一起比较。
7. 正式基准必须经过审核和版本控制。
8. 已知 Bug 不得自动成为长期兼容契约。

**最终目标不是证明 Python 和 Java 的 JSON 看起来相似，而是证明它们在相同输入、相同依赖状态和相同业务条件下，产生相同的可观察业务结果。**