# 26 MQTT 设备直联与三链路验证（A 设备接入 / B 上亿容量 / E2E 全链贯通）

> 日期：2026-12-14　分支：`docs/unified-lakehouse-v1`
> 相关：[`06-任务现状与交接.md`](06-任务现状与交接.md) §27~§28、[`25-PG18-1亿行列存实测.md`](25-PG18-1亿行列存实测.md)、[`../iotda/03-交接文档.md`](../iotda/03-交接文档.md)
> 复现脚本：`car-monit-flink/scripts/run-link-a.sh`、`run-link-b.sh`、`run-link-e2e.sh`
> 证据目录：`docs/flink/evidence/20261214-mqtt-link/`、`20261214-mqtt-e2e/`、`20261214-mqtt-e2e-earliest-bug/`

---

## 0. 结论摘要

- **IoTDA 免费单元装不下上亿数据**：10 TPS / 10,000 条/天。1 亿条按日限要 **10,000 天（27.4 年）**，
  按 TPS 限也要 **115.7 天**。所以「设备接入」和「上亿容量」必须拆成两条链路验证。
- **链路 A（设备接入）已跑通**：MQTT 设备 → 自建 Mosquitto → `iotda-bridge` → Kafka
  `traffic.raw.v1`，`received=86 mapped=86 sent=86 dlq=0`，86 个 `eventId` 全唯一、
  8 类事件全覆盖、契约 9 项必填与 T004 全通过，`sourceSystem=MQTT_BROKER`。
- **离线补投验证通过**：桥接停机期间发 54 条，重启后全部补投（Kafka 86→140），
  `cleanSession=false` + broker `persistence=true` 生效。
- **数据链路环节与 IoTDA 链路完全一致**：只换了输入源（AMQP → MQTT），
  契约映射、Kafka topic、Flink 下游、PG 落库口径一处未改。
- **链路 B（上亿容量）已跑通**：PG 18.7 + Citus 14.2 columnar，**1.7 亿行**
  （门架 1 亿 + 其余 7 表各 1000 万），纯写入 **521.4 s / 326,045 行/s**，
  数据 19 GB（117.8 B/行）、含索引 31 GB（193.8 B/行），8 张表全部列存，结论 PASS。
- **链路 E2E（全链贯通）已跑通**：MQTT → Mosquitto → bridge → Kafka → **Flink 作业** →
  PG18 列存 + Redis，`published=274` = Kafka `+274` = `ods_raw_event_archive +274`，
  DLQ 0 条，轨迹 5 条 / outbox 20 条 / Redis 19 key，**TrailVerifier 11 项全绿**。
- **列存的两个硬限制（本轮实测确认）**：citus columnar **不支持 DELETE/UPDATE**
  （`UPDATE and CTID scans not supported for ColumnarScan`）、**不支持
  `INSERT ... ON CONFLICT`**（`columnar_tuple_insert_speculative not implemented`）。
  因此「整表转列存」对任何被 sink 写的表都不可行，必须走 §6 的冷热分区方案。
- **一次真实事故**：链路 B 首次以 `--rows=100000000` 启动，实际是「**每表** 1 亿」= 8 亿行，
  把 Windows D: 盘写满 → COPY 抛 `SIGBUS` → WSL 的 ext4 损坏。处置与教训见 §5。

---

## 1. 为什么必须绕开 IoTDA

截图实测的免费单元配额：

| 项 | 免费单元 S0 | 1 亿条需要 | 结论 |
|---|---|---|---|
| 消息速率 | 10 TPS | 10,000,000 s ≈ **115.7 天** | 不可行 |
| 日配额 | 10,000 条/天 | **10,000 天 ≈ 27.4 年** | 不可行 |
| 设备数 | 1 / 1000 | 1 台够用 | 够 |

IoTDA 免费实例只适合**功能验证**，不适合容量验证。这不是配置问题，是配额量级差 3~4 个数量级。

因此本轮拆成两条链路：

```
链路 A（接入正确性）  MQTT 设备 ──► Mosquitto(自建) ──► iotda-bridge ──► Kafka traffic.raw.v1
                                                                              │
                                                                              ▼
                                                                    Flink 拼接 / PG 落库（既有）

链路 B（存储容量）    模拟器 bulk ──COPY──► PG 18.7 + Citus 14.2 columnar（jl_data01 8 张表）
```

两条链路**共用同一套表结构与同一个模拟器 jar**，所以链路 B 的落库口径与链路 A 的下游一致，
只是绕开了消息通道——容量验证本来就不需要走网络。

---

## 2. 链路 A：实现

### 2.1 代码改动（两个模块）

| 模块 | 改动 | 文件 |
|---|---|---|
| `flink-trail-simulator` | 新增 `--mode=mqtt`，把「上报端」抽象成 `EventPublisher`，鉴权/topic 策略抽象成 `MqttAuthStrategy` | `mqtt/EventPublisher.java`、`mqtt/MqttAuthStrategy.java`、`mqtt/PlainAuthStrategy.java`、`mqtt/GenericMqttPublisher.java` |
| `flink-trail-iotda-bridge` | 新增 `--source=mqtt`，把「输入源」抽象成 `MessageSource`，AMQP 与 MQTT 两种实现 | `MessageSource.java`、`MqttConsumer.java` |

抽象的目的不是「以后好扩展」，而是让**两种模式共用同一段发布循环与同一段信封映射**：
`SimulatorCli.runPublishLoop()` 与 `BridgeApp` 的 handler 都只有一份，模式差异全在策略对象里。

### 2.2 四个关键设计决策

**① 报文体逐字节复用 IoTDA 格式**

`PlainAuthStrategy.encode()` 直接调 `IotdaMqttPublisher.toMessageReport(event)`：

```java
@Override
public String encode(SimEvent event) {
    return IotdaMqttPublisher.toMessageReport(event);
}
```

这样下游（桥接的 `IotdaMessage.parse`、`EnvelopeMapper`）**一行都不用改**。
有专门的守护测试 `PlainAuthStrategyTest.encodeMatchesIotdaReport` 逐字节比对两种模式的报文。

**② topic 末段携带事件类型**

```
{prefix}/{deviceId}/{stateType}      例：traffic/dev001/GantryCapture
```

桥接订阅 `traffic/+/+`。把类型放末段而不是首段，是为了让 `traffic/+/+` 这一个通配订阅
同时拿到「哪个设备」和「什么类型」，不需要按类型建 8 个订阅。

**③ deviceId 从 topic 兜底**

MQTT 直连的报文里没有 `device_id` 字段（IoTDA 的 `notify_data.header.device_id` 是平台加的）。
`IotdaMessage.parse(externalTopic, json)` 增加了从 topic 反解设备号的能力：

```java
static String deviceIdFromTopic(String topic) {
    String[] parts = topic.split("/");
    if (parts.length < 3) return null;
    String last = parts[parts.length - 1];
    for (StateType type : StateType.values()) {
        if (type.code().equals(last)) return parts[parts.length - 2];
    }
    return null;
}
```

**④ 信封来源标识必须区分**

`EnvelopeMapper` 原来硬编码 `SOURCE_SYSTEM = "HUAWEI_IOTDA"`，导致 MQTT 数据也被标成华为 IoTDA。
现在改成构造参数：

| 输入源 | `sourceSystem` | `eventId` 前缀 | `traceId` 前缀 |
|---|---|---|---|
| AMQP（IoTDA） | `HUAWEI_IOTDA` | `IOTDA:` | `iotda-` |
| MQTT（自建 broker） | `MQTT_BROKER` | `MQTT:` | `mqtt-` |

`shortSourceName()` 保留 `HUAWEI_` 前缀剥离逻辑，所以 IoTDA 链路的既有标识**向后兼容不变**。

### 2.3 两个踩过的坑

**坑 1：`notify_data` 兜底条件写宽了，静默改变既有语义**

MQTT 报文没有 `notify_data` 外壳，所以 `IotdaMessage.parse` 需要兜底。第一版写成：

```java
if (!body.isObject() || body.size() == 0) { body = root; }   // ✗ 错的
```

结果 `{"resource":...,"notify_data":{"body":{}}}` 这种**AMQP 侧畸形报文**（body 恰好为空）
被误判成「无外壳」，于是不再返回 null，而是带着空 body 继续往下走——本该进 DLQ 的报文
变成了脏数据。既有测试 `returnsNullWhenNoPayload` 立刻失败。

正确写法是判断「**外壳不存在**」而不是「body 为空」：

```java
JsonNode notify = root.path("notify_data");
if (!notify.isObject()) { body = root; }   // ✓ 只兜底「没有 notify_data」
```

**教训**：兼容性兜底的条件必须精确到「结构是否存在」，不能顺手把「内容为空」也纳进去。

**坑 2：`CountDownLatch` 复用导致断线后退化成忙循环**

`MqttConsumer.run()` 里如果只建一个 latch，`connectionLost` 之后 `await()` 立即返回，
`while(running)` 变成空转。修法是每轮循环新建 latch：

```java
while (running.get()) {
    CountDownLatch latch = new CountDownLatch(1);
    currentLatch = latch;          // volatile，stop()/connectionLost() 都 countDown 这一个
    try { connectAndSubscribe(mqtt); latch.await(); }
    catch (MqttException e) { /* 退避后重连 */ }
    finally { closeQuietly(); }
}
```

另外 Paho 的 `setAutomaticReconnect(true)` **不会恢复订阅**，所以 `connectComplete` 里
必须显式重订阅：

```java
if (reconnect) { mqtt.subscribe(subscription, qos); }
```

### 2.4 ACK 语义

Paho 在 `messageArrived` **正常返回后**才发 PUBACK。所以：

```java
if (!handler.handle(topic, body)) {
    throw new MqttException(...);   // 抛异常 → 不确认 → broker 保留重投
}
```

这条链路里「不确认」比「确认后丢」安全：宁可重复投递（下游按 `eventId` 去重），不可静默丢。

---

## 3. 链路 A：实测结果

环境：Mosquitto 2.0（容器 `cmt-mosquitto`，host 网络，1883）、Kafka 4.0（容器 `kafka4.0`）。

### 3.1 鉴权生效

```
匿名发布被拒: OK          # mosquitto_pub 无凭据 → 失败，证明 allow_anonymous false 生效
凭据发布成功: OK
```

先验证「匿名必须失败」再验证「凭据必须成功」，两条都过才继续——否则后面测出来的
「跑通」可能只是因为 broker 根本没鉴权。

### 3.2 主链路

| 指标 | 值 |
|---|---|
| 模拟器 published | 86 |
| 桥接 `received / mapped / sent` | 86 / 86 / 86 |
| `sendFailed` / `dlq` | 0 / 0 |
| Kafka `traffic.raw.v1` offset 增量 | +86（0 → 86，精确对应） |
| `eventId` 唯一数 | **86 / 86** |
| 契约 9 项必填缺失条数 | 0 |
| T004 `ingestTime >= eventTime` 违反条数 | 0 |
| 8 类事件覆盖 | 全 8 类（门架 39、卡口 34、入口 2、出口 2、省界 2、服务区 2、收费站 4、省界称重 1） |

信封抽样（首条）：

```json
{
  "eventId": "MQTT:FeeStationEnter:E1797227078234001",
  "stateType": "FeeStationEnter",
  "sourceSystem": "MQTT_BROKER",
  "deviceId": "dev001",
  "traceId": "mqtt-dev001",
  "eventTime": "2026-12-14T10:56:34.000+08:00",
  "ingestTime": "2026-12-14T13:44:39.659+08:00",
  "schemaRef": "traffic-event/1",
  "payload": { "...": "业务字段 40+ 个" }
}
```

### 3.3 离线补投（不丢消息的前提）

流程：停桥接 → 发 54 条 → 起桥接 → 期望全部补投。

| 指标 | 值 |
|---|---|
| 桥接重启后 `received / mapped / sent` | 54 / 54 / 54 |
| Kafka offset | 86 → 140（+54） |
| `dlq` | 0 |

成立条件是两处配置同时正确，缺一不可：

| 端 | 配置 | 作用 |
|---|---|---|
| 桥接 | `cleanSession=false` + 固定 `clientId` | broker 保留会话与离线队列 |
| broker | `persistence true` | broker 重启也不丢队列 |

### 3.4 证据清单

`docs/flink/evidence/20261214-mqtt-link/`：

| 文件 | 内容 |
|---|---|
| `bridge.log` / `bridge.out` | 桥接主链路日志（`received=86 mapped=86 sent=86 dlq=0`） |
| `bridge-reconnect.log` / `.out` | 离线补投日志（`received=54`） |
| `simulator.log` | 模拟器上报日志（`published=86`） |
| `simulator-offline.log` | 离线期间的上报日志 |
| `kafka-sample.jsonl` | 86 条 Kafka 信封原始样本（可直接 `python -m json.tool` 查看） |

---

## 4. 链路 B：PG 18.7 + Citus 14.2 列存

### 4.1 镜像

`car-monit-lakehouse/scripts/Dockerfile.pg18-citus`：

```dockerfile
FROM docker.1ms.run/library/postgres:18.7
RUN set -eux; \
    apt-get install -y --no-install-recommends curl ca-certificates; \
    curl -fsSL https://install.citusdata.com/community/deb.sh | bash; \
    apt-get install -y --no-install-recommends postgresql-18-citus-14.2; \
    test -f /usr/lib/postgresql/18/lib/citus.so; \
    test -f /usr/lib/postgresql/18/lib/citus_columnar.so; \
    apt-get purge -y --auto-remove curl
```

构建耗时约 **19.5 分钟**（瓶颈是 `install.citusdata.com` 的 apt 源，与镜像源无关）。
`test -f` 两行是必要的：apt 报成功但 `.so` 缺失的情况会让人在 `CREATE EXTENSION` 时才踩坑。

### 4.2 表结构与列存转换

沿用 `jl_data01` 的 8 张 ODS 流水表（与链路 A 落库的同一套表），流程：

```bash
psql -f deploy/sql/01-base-tables.sql      # 建表（heap）
psql -f deploy/sql/02-trail-tables.sql     # zdata_trail_fitting（保持 heap）
ALTER TABLE jl_data01.<t> SET ACCESS METHOD columnar;
ALTER TABLE jl_data01.<t> SET (columnar.compression='lz4',
                               columnar.stripe_row_limit=150000,
                               columnar.chunk_group_row_limit=10000);
```

两个必须显式做的动作：

1. **`SET ACCESS METHOD` 之后必须 `ALTER TABLE ... SET (columnar.*)`**。`ALTER` 转换**不写**
   `columnar.options`，不显式落库的话，同一张表会因会话 GUC 不同而切出不同 stripe，
   不可复现（见 [`24`](24-PG17-18列存生产化与造数口径修正.md) §4）。
2. **压缩算法用 `lz4` 不用 `zstd`**。列存写入是 CPU 密集，lz4 明显快、体积只多约 30%；
   容量验证看的是「能不能装下」，不是极限压缩率。

### 4.3 列存上唯一踩到的代码缺陷：索引重建整段回滚

**现象**：造数写完 800 万行后抛

```
ERROR: unsupported access method for the index on columnar table ods_rt_szdn_snapshot_flow_addcode
```

**根因有两层**：

1. `03-indexes.sql` 里有一条 `USING BRIN` 索引。citus columnar **只支持 btree**，
   BRIN 在列存表上必然失败。（BRIN 依赖物理顺序，列存本来就不适用——列存自己就有
   stripe min/max 裁剪。）
2. `IndexMaintenance.recreateFromScript()` 把整段脚本丢给 `Statement.execute(String)` 一次执行。
   PG 的简单查询协议会把多语句当成**一个隐式事务**，一条失败 → **整段回滚**。
   于是造数"成功"了，索引却一个都没建回来。

**修法**：逐条执行 + 分类处理（`IndexMaintenance.java`）

```java
List<String> statements = splitStatements(sql);   // 识别 -- 注释、'...'、$$...$$ 美元引用
for (String s : statements) {
    try { st.execute(s); executed++; }
    catch (SQLException e) {
        if (isColumnarUnsupported(e)) skipped.add(...);   // 列存不支持 → 告警跳过
        else failed.add(...);                             // 其余 → 聚合抛错
    }
}
```

`splitStatements()` 必须能识别 `DO $$ ... END $$;` —— 块内也有分号，按 `;` 裸切会把
PL/pgSQL 块切碎。新增 `IndexMaintenanceTest` 8 个用例守护，其中
`splitsRealIndexScript` 直接对真实 `03-indexes.sql` 断言「能切出 ≥10 条、BRIN 恰好单独一条、
DO 块完整保留」。

### 4.4 造数结果

**口径**：门架 1 亿 + 其余 7 表各 1000 万 = **1.7 亿行**，`threads=2`、`commit_rows=500000`、
`bulk_index_mode=true`（导入前删二级索引、导入后重建）、`columnar.compression=lz4`、
`stripe_row_limit=150000`、`chunk_group_row_limit=10000`、`fsync=on`。

| 指标 | 值 |
|---|---|
| 目标行数 | 170,000,000 |
| **实际行数（逐表 `count(*)`）** | **170,000,000**（门架 1 亿 + 7×1000 万，逐表精确命中） |
| 纯写入耗时 | **521.4 s** |
| **纯写入吞吐** | **326,045 行/s**（不含索引重建与 ANALYZE） |
| 索引重建耗时 | 1,247 s（1768 − 521），62 个索引 / 12 GB |
| 端到端墙钟 | **1,768 s**（含 JVM 启动、索引重建、ANALYZE） |
| 端到端吞吐 | 96,154 行/s |
| 纯数据体积 | **19 GB** → **117.8 B/行** |
| 索引体积 | 12 GB（62 个） |
| 总占用 | **31 GB** → **193.8 B/行** |
| heap 残留表 | 0（8 张全部 columnar） |
| 列存不支持的索引 | 1 条（`idx_gantry_snapshottime` BRIN），按预期跳过 |
| 结论 | **PASS** |

**与 [`25`](25-PG18-1亿行列存实测.md) 的 103,489 行/s 差异从哪来**：不是硬件变快，是口径不同——
25 号用的是 `zstd` + 18 列窄表（272 B/行），本轮是 `lz4` + 40~80 列宽表。
lz4 的 CPU 成本明显低于 zstd，而宽表的行数吞吐反而更高（每行携带的业务字段更多）。
两个数字不可直接比较，比较时必须以「行宽 + 压缩算法」为前提。

**瓶颈在服务端，不在造数端**：造数进程客户端 CPU 累计 726.4 s，平均 **0.41 核 / 配额 4 核**。
也就是说加线程不会更快——写入受限于 PG 侧的 fsync 与列存压缩，`threads=2` 不是短板。
这一点与 [`14`](14-造数调优与全链路测试记录.md) 的「2 线程最优」结论一致：
线程数上去之后，客户端只是在等服务端。

**一个必须记住的坑：`n_live_tup` 在列存上不可信。** 首次跑完汇总报出
「实际新增 4,709,604,000 行、7.0 B/行」——因为 `pg_stat_user_tables.n_live_tup` 把
1 亿行的门架表虚报成 **43 亿**。citus 14.2 的列存表统计口径与 heap 不同，
行数必须逐表 `count(*)`（列存 `count(*)` 走 stripe 元数据，很快）。
`run-link-b.sh` 已改为 `count_rows()` 逐表 `count(*)`，并加了 `--verify-only` 模式，
可以不重灌数据直接按现有内容重算汇总。

### 4.5 行数语义坑（重要）

模拟器的 `--rows=N` 是「**每张表** N 行」，8 张表合计 **8N**：

```
--rows=1000000   → 总行数 8,000,000     （冒烟实测：27.7 s，288,725 行/s）
--rows=100000000 → 总行数 800,000,000   ← 首次启动用的就是这个，直接把盘写满
```

要「总行数」必须用 `--table-rows` 逐表指定（支持短名别名）：

```bash
--table-rows=gantry=100000000,fee=10000000,prov=10000000,station=10000000,\
enter=10000000,exit=10000000,weight=10000000,service=10000000
# 门架 1 亿 + 其余 7 表各 1000 万 = 1.7 亿行
```

`run-link-b.sh` 已把默认值改成上面这组，并在脚本头与 `--help` 里写清了这个坑。

---

## 5. 事故：D: 盘写满 → SIGBUS → WSL ext4 损坏

这一节是本轮最贵的经验，按时间顺序如实记录。

### 5.1 现象

造数跑到第 9 分钟（约 210 万行程）时：

```
#  A fatal error has been detected by the Java Runtime Environment:
#  SIGBUS (0x7) at pc=0x000072288c3d0f1d
```

紧接着整个 WSL 实例消失（`wsl -l -v` 显示 `Stopped`），再启动报
`Wsl/Service/CreateInstance/E_FAIL`。恢复启动后，`/usr/bin/*` 全部
`Input/output error`，连 `getpwnam(root)` 都失败——**ext4 已不可用**。

### 5.2 根因

| 层 | 事实 |
|---|---|
| 直接原因 | `--rows=100000000` = 8 亿行，需要约 40~60 GB；Windows **D: 盘只剩 14 MB** |
| 为什么是 SIGBUS | 写满文件系统时 `mmap` 的页无法回写，内核向进程发 `SIGBUS`（不是 OOM 的 `SIGKILL`） |
| 为什么 WSL 起不来 | `ext4.vhdx` 在 `D:\wsl\`，vhdx 需要增长时无空间可分配 |
| 为什么 ext4 坏了 | 崩溃时 ext4 journal 未提交，VHDX 自身也留下未回放的日志 |

**关键认知**：`free -m` 显示内存充足、`df` 在 WSL 内部显示 917 GB 可用——
但**这两个都不是真实约束**。真实约束是 Windows 侧 `D:` 的物理剩余，
而 WSL 内部的 `df` 看到的是 vhdx 的**虚拟容量**（1007 GB），与宿主剩余空间无关。

### 5.3 处置步骤（可复现）

1. **腾空间**：把 `D:\IoTDAPak`（36.56 GB）迁到 `C:`，D: 从 14 MB 回到 39 GB。
2. **建临时发行版**（`wsl --mount` 需要管理员，非提权会话做不到，改走 qemu-nbd）：

   ```powershell
   # 下载 Ubuntu WSL rootfs（cloud-images.ubuntu.com 可达）
   wsl --import wsl-repair C:\wsl-repair\distro C:\wsl-repair\noble-rootfs.tar.gz --version 2
   ```

3. **回放 VHDX 日志**（关键一步，之前所有"文件系统损坏"的表象都是它造成的）：

   ```bash
   qemu-img check -r all /mnt/d/wsl/openEuler-24.03-LTS-SP4/ext4.vhdx
   # → No errors were found on the image.
   ```

   回放后 `dumpe2fs -h` 立刻能读出超级块（`Filesystem state: clean`，`needs_recovery`）。

4. **用 qemu-nbd 暴露成块设备并 fsck**（避开需要管理员的 `wsl --mount`）：

   ```bash
   modprobe nbd max_part=16
   qemu-nbd --connect=/dev/nbd0 /mnt/d/wsl/openEuler-24.03-LTS-SP4/ext4.vhdx
   e2fsck -y /dev/nbd0
   qemu-nbd --disconnect /dev/nbd0
   ```

   前置条件：`wsl --shutdown` 先释放 vhdx 句柄，否则 `qemu-img`/`qemu-nbd` 报 `Permission denied`。

### 5.4 四条教训

1. **磁盘检查要看宿主**。脚本里检查 `df` 必须查「vhdx 所在盘」，不是 WSL 内部的 `/`。
   `run-link-b.sh` 现在检查 `$PG_DATA_DIR` 所在分区，并要求 ≥ 25 GB。
2. **行数参数要看清是「每表」还是「总量」**。`--rows` 是每表，8 表就是 8 倍。
3. **`SIGBUS` 先查磁盘，不是内存**。`SIGKILL` 才是 OOM；`SIGBUS` 基本等于「文件系统写不进去」。
4. **别急着判定"文件系统损坏"**。VHDX 有未回放日志时，从 WSL 里看就是一堆
   `Input/output error`，很像 ext4 挂了；先 `qemu-img check -r all` 回放日志，往往就好了。

---

## 6. 链路 E2E：全链贯通实测

### 6.1 为什么还需要第三条链路

前两条各缺一半：

| 链路 | 覆盖到哪 | 缺什么 |
|---|---|---|
| A | 设备 → broker → bridge → Kafka | **没有 Flink 作业**，PG 里没有数据 |
| B | 模拟器 bulk → PG | **绕过 Flink**，验证的是存储吞吐而非流处理 |

所以链路 A 的「数据链路环节与 IoTDA 链路一致」只证明到 Kafka 为止；
Flink 作业在真实 Kafka + 真实 PG18 列存上的行为，需要第三条链路来验。

```
MQTT 设备（--mode=mqtt）
  → Mosquitto 2.0（鉴权 + persistence）
  → iotda-bridge（IOTDA_SOURCE=mqtt，IOTDA_SINK=kafka）
  → Kafka traffic.raw.v1
  → TrailPipelineJob（mini-cluster，parallelism=2）
      ├→ ods_raw_event_archive / 8 张 ODS 明细表（JDBC sink）
      ├→ zdata_trail_fitting（轨迹聚合 + outbox 同事务）
      └→ Redis trail:*（实时轨迹）
  → TrailVerifier 11 项一致性校验
```

### 6.2 为此新增的编排能力

`flink-trail-tools` 新增 **`job` 子命令**（`JobCli`）：只提交作业、不造数，数据由外部进程灌入。

原有的 `e2e-real` 内嵌模拟器直接发 Kafka，一条命令跑完很方便，但**没法把 MQTT 和桥接纳入链路**。
`job` 与 `e2e-real` 共用 `TrailPipelineJob.build()`，拓扑完全一致，不存在两套作业代码。

输出 `JOB_READY <jobId>` 供脚本等待，`--duration=0`（默认）阻塞到 SIGTERM，
收到信号时先 `cancel()` 让 sink 走完 close 刷盘。

### 6.3 列存不能整表用——这是本轮最硬的结论

第一版脚本把「所有流水表」都 `ALTER TABLE ... SET ACCESS METHOD columnar`，
结果作业的每一条写入都被拒：

```
ERROR: UPDATE and CTID scans not supported for ColumnarScan
ERROR: columnar_tuple_insert_speculative not implemented
```

| 限制 | 触发点 | 影响 |
|---|---|---|
| 不支持 DELETE / UPDATE | `RawOdsJdbcSink` 的「先 DELETE 再 INSERT」幂等、`TrailFittingJdbcSink` 的 `DELETE by cid` | ODS 与轨迹**全部写入失败**，进 DLQ |
| 不支持 `INSERT ... ON CONFLICT` | `ods_raw_event_archive` 的 `ON CONFLICT (event_id) DO NOTHING` | 归档表也写不进去 |
| 不支持 BRIN 等索引 | `03-indexes.sql` 的 `USING BRIN` | 索引重建整段回滚（见 §4.3 EV-23） |

**正确用法是 `06-cold-hot-partitions.sql` 的冷热分区**（脚本设计说明里已写明这个限制）：

| 分区 | 存储 | 承载 |
|---|---|---|
| `_p_hist` | columnar，append-only | 历史数据（99%） |
| `_p_hot` | heap + 主键 | 实时写入与幂等 upsert |
| `_p_max` | heap + 主键 | 兜底越界时间 |

e2e 脚本因此改为执行 06 + 07，只让 `_p_hist` 是列存。实测 8 张 columnar / 27 张 heap，
作业写入全部成功。

### 6.4 实测结果（`evidence/20261214-mqtt-e2e/`）

| 指标 | 值 |
|---|---|
| 上报 | `trips=20 rate=5 duration=40s` → `published=274 failed=0` |
| 桥接 | `received=274 mapped=274 sent=274 sendFailed=0 dlq=0` |
| Kafka | `traffic.raw.v1` 760 → 1034（**+274**），DLQ **+0** |
| ODS 归档 | **+274**（与 Kafka 增量逐条相等） |
| 轨迹 | +5 条，`cid` 无重复，幂等 upsert 生效 |
| Outbox | +20 条变更事件 |
| Redis | `trail:*` 19 个 key |
| 一致性 | **TrailVerifier 11 项全绿**（含「相邻点速度物理可达」「轨迹点覆盖多源类型」） |

### 6.5 三个被这条链路揪出来的缺陷

| 编号 | 缺陷 | 表现 | 修复 |
|---|---|---|---|
| **EV-25** | `run-link-e2e.sh` 用 `--startup-mode=earliest` + 每轮新 `group.id` | 作业**从 Kafka 最早位点全量重放**，历史 716 条混进本轮，`archive` 显示 760 而实际只发了 44 条；更糟的是多轮数据混在一条轨迹里，TrailVerifier 报「相邻点 2612 km/h」这类**假阳性**，看起来像造数端坏了 | 改 `latest`（时序是「先起作业再灌数」，latest 正好），并让校验全部按**基线增量**判定。修完 11 项全绿，`archive +274 = Kafka +274` |
| **EV-26** | 脚本整表转列存 | 见 §6.3，所有写入被拒 | 改走 06/07 冷热分区 |
| **EV-27** | `DictionarySeeder` 在 `setAutoCommit(false)` 之后执行 `SET search_path` | 字典表若为列存，`DELETE` 失败使事务 abort，`SET` 随事务回滚，后续所有语句报 **`relation "ods_szdn_gantry" does not exist`**——错误信息完全误导，真实原因是事务已中止 | `SET search_path` 移到 autocommit 上下文执行 |
| **EV-28** | `ToolCli.seed-dict` 不透传 `--schema` | 多 schema 环境下字典播到默认 `jl_data01`，作业读的却是 `jl_e2e`，表现为「字典 0 行、轨迹点解析不出站名」 | 补 `--schema` 透传 |

EV-25 的教训值得单独记：**「造数数据质量差」这个判断可能是脚本自己造成的**。
先怀疑验证工具，再怀疑被测对象。

---

## 7. 复现方式

```bash
# 链路 A：MQTT 设备 → broker → bridge → Kafka
export MQTT_PASSWORD=sim-test-2026
bash car-monit-flink/scripts/run-link-a.sh --trips=2 --offline-test

# 链路 B：模拟器 bulk 直写 PG18 列存（默认门架 1 亿 + 其余 7 表各 1000 万）
export PG_PASSWORD=pg-test-2026
bash car-monit-flink/scripts/run-link-b.sh --threads=2 --keep-pg

# 链路 E2E：MQTT → broker → bridge → Kafka → Flink → PG18 列存 + Redis
#   前置：Mosquitto / Kafka / PG18 三个容器在跑，Redis 可达
set -a && . car-monit-flink/deploy/mqtt/.env && set +a
bash car-monit-flink/scripts/run-link-e2e.sh            # 默认 trips=20 rate=5
bash car-monit-flink/scripts/run-link-e2e.sh --keep     # 保留 schema 便于复查
bash car-monit-flink/scripts/run-link-e2e.sh --no-columnar   # 全 heap 对照

# 只做环境自检，不灌数
bash car-monit-flink/scripts/run-link-b.sh --dry-run
```

三个脚本都**不含 jar**：jar 不存在时会直接报错并给出构建命令
（`mvn -pl <module> -am -DskipTests package`）。

e2e 脚本用独立 schema `jl_e2e`，**不会碰链路 B 的 `jl_data01`**；
默认结束时 `DROP SCHEMA`，加 `--keep` 保留。

---

## 8. 已知限制

| 项 | 说明 |
|---|---|
| IoTDA 免费单元 | 10 TPS / 10,000 条/天，只能做功能验证，容量验证必须走链路 B |
| **列存与 upsert 不兼容** | columnar 不支持 DELETE/UPDATE 与 `ON CONFLICT`，被 sink 写的表必须 heap；列存只承载 `_p_hist` 历史分区与 bulk 造数（见 §6.3） |
| `zdata_trail_fitting` | 保持 heap（分区表转列存要逐分区处理），本轮 `--seed-trails=false` 未写入 |
| 列存索引 | 只支持 btree；`USING BRIN` 会被跳过（预期行为，已告警） |
| Mosquitto `message_size_limit` | 2.0 已标记废弃，建议改 `max_packet_size`；当前仅告警不影响功能 |
| 模拟器 `device_demo_mqttnet.exe` | .NET Framework 4.5.2 Windows 专属，Linux 容器跑不了；本轮用 Java 模拟器的 `--mode=mqtt` 替代 |
| e2e 未接 Flink 集群 | 用 mini-cluster（单 JVM）跑，未验证 JobManager/TaskManager 分离部署下的 checkpoint 与重启；该场景由 `full-link-test.sh` 覆盖 |
| e2e 未接 ES relay | outbox 停在 PENDING，`--require-outbox-drained=false`；relay 由 `cdc-acceptance.sh` 覆盖 |
