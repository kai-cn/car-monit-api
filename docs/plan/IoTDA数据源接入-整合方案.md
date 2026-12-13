# IoTDA 数据源接入统一湖仓链路 · 整合方案

> 分析对象：`car-monit-flink/flink-trail-simulator`（造数模拟器）+ `contracts/unified-platform`（事件契约）
> 环境基线：公有云 IoTDA 实例 `e4f7c293dc`（华北-北京四 / 免费单元 S0）+ WSL 边缘节点 `edge-wsl-01`
> 日期：2026-12-14

---

## 1. 结论前置

**模拟器已经在扮演 IoTDA 了。** `UnifiedProducer.toEnvelopeJson()` 第 92 行硬编码：

```java
envelope.put("sourceSystem", "HUAWEI_IOTDA");
```

且契约 `contracts/unified-platform/index.json` 的 12 个来源里，**8 个是 `HUAWEI_IOTDA.*`**（门架抓拍、收费站抓拍、省界抓拍、省界称重、服务区抓拍、卡口流水、收费站入口、收费站出口）。

这意味着整合**不是改造下游**，而是**补一个真实数据源**：只要 IoTDA 侧产出的信封与模拟器同构，Flink 侧一行代码都不用改。

整合的落点因此非常明确：

```
真实设备 ──MQTT──> IoTDA ──?──> 契约信封 ──> Kafka ──> Flink（不动）
```

中间那个 `?` 就是本方案要解决的问题。

---

## 2. 现状：模拟器在链路中的真实位置

### 2.1 五种运行模式

`SimulatorCli` 支持 `produce / dump-network / seed-dictionary / mutate / bulk`。与数据链路相关的只有两种：

| 模式 | 作用 | 是否进 Kafka |
|---|---|---|
| `produce` | 按速率生成行程流水，写 Kafka | **是** |
| `bulk` | 批量直接写 ODS 表（COPY 协议） | 否，绕过 Kafka |
| `dump-network` | 导出路网 JSON | 否 |
| `seed-dictionary` | 路网写基础表 | 否 |
| `mutate` | 改写存量数据模拟变更 | 否 |

`produce` 的数据流：

```
TripPlanner.plan()  →  TripPlan（一辆车一趟行程，含门架/收费站/服务区轨迹点）
      ↓
EventFactory.build() →  List<SimEvent>（8 类事件）
      ↓
UnifiedProducer.send() →  Kafka（key=plateKey，value=信封 JSON）
```

### 2.2 信封结构（整合必须对齐的部分）

`raw-envelope.v1.schema.json` 必填 9 项：`schemaVersion / eventId / sourceSystem / sourceEventType / sourceKey / operation / eventTime / ingestTime / payload`。

模拟器实际产出的完整信封：

```json
{
  "schemaVersion": 1,
  "eventId": "IOTDA:GantryCapture:{sourceKey}",
  "pointUuid": "...",
  "stateType": "GantryCapture",
  "sourceEventType": "GantryCapture",
  "operation": "INSERT",
  "versionQuality": "SOURCE_VERSION_UNKNOWN",
  "sourceSystem": "HUAWEI_IOTDA",
  "deviceId": "...",
  "eventTime": "2026-12-11T10:20:30+08:00",
  "ingestTime": "2026-12-11T10:20:31+08:00",
  "plateRaw": "...",
  "locationCode": "...",
  "direction": true,
  "sourceKey": "...",
  "payload": { "big_id": "...", "snapshottime": "...", "platenumber": "赣B21E85", ... }
}
```

`payload` 用的是**真实 ODS 表列名**（`big_id` / `snapshottime` / `platenumber` / `gantrycode` …），不是自定义字段。这是 `EventFactory.addGantryCapture()` 里逐字段 `put` 出来的，与《车辆轨迹数据说明文档2》的 7 张 ODS 表严格对齐。

> **这一条决定了设备物模型的设计方向**：IoTDA 上报的属性名必须直接落成 ODS 列名，否则桥接层要做一次重命名映射，多一层就多一处出错点。

### 2.3 一个必须先对齐的坑：两个 topic

| 组件 | topic |
|---|---|
| 模拟器 `UnifiedProducer` 默认 | `device-raw-data` |
| `scripts/full-link-test.sh` 创建 | `device-raw-data` |
| `flink-trail-archive/ArchiveConfig` 默认 | **`traffic.raw.v1`** |
| 契约样本 `sourceTopic` 字段 | **`traffic.raw.v1`** |

新架构（v1.4）的目标 topic 是 `traffic.raw.v1`，`device-raw-data` 是旧链路口径。**接入器必须写 `traffic.raw.v1`**，否则数据进不了 Bronze 归档。

---

## 3. 环境约束（实测结论，非推测）

### 3.1 网络方向：只能本地拉，不能云端推

本机在 NAT 后，WSL 内 Kafka 公网不可达。IoTDA 的规则引擎「HTTP 推送」「转发到 Kafka」都要求目标公网可达，**本地直接作为推送目标不可行**。

唯一可行方向是**本地主动连出去**：AMQP 队列订阅。

### 3.2 edgehub 是封闭总线，设备不能直连

实测 `127.0.0.1:7882` 四种身份组合全部被拒：

```
[1] 空 clientId              → CONNACK rc=5 not authorized
[2] 普通 clientId            → CONNACK rc=5 not authorized
[3] 边缘节点 device_id 身份   → CONNACK rc=5 not authorized
[4] 子设备风格 clientId       → CONNACK rc=5 not authorized
```

edgehub 的 7882 只接受**由 edgedaemon 签发 verify_code 的已注册模块**，不是开放给外部设备的 MQTT broker。所以「设备 → 边缘 hub → Kafka」这条捷径走不通。

### 3.3 已就绪的 IoTDA 侧资产

| 资产 | 值 | 状态 |
|---|---|---|
| 实例接入点（设备侧） | `e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com:8883` | 已验证 `CONNACK rc=0` |
| 设备 dev001 | `6b1ebd29cbb0cf6bb9a07e1f_dev001` | 认证类型密钥，可连 |
| 边缘节点 | `1329652736215756800` | 已作为 IoTDA 设备接入 |
| 边缘节点所属产品 | `6b1ecbdd7f2e6c302fb68a8c` | — |
| edgehub 上云通道 | 同上 `e4f7c293dc.st1...` | 心跳正常 |

**关键事实**：边缘节点本身就是 IoTDA 实例下的一个设备。它和 dev001 在同一个实例里，共用同一套接入点。

### 3.4 待确认项

| 项 | 影响 | 状态 |
|---|---|---|
| ~~免费单元 S0 是否开放「数据订阅 / AMQP 队列」~~ | ~~决定路径 A 是否可行~~ | ✅ **已确认支持**（2026-12-14 控制台实测：「数据转发」页存在「AMQP消息队列」标签页） |
| 免费单元单设备消息速率上限 | 决定能否压测 | 待确认，控制台配额页 |
| IoTDA 消息体大小上限 | 门架抓拍 payload 约 1KB，需确认 | 待确认，文档默认 1MB，够用 |

**已发现的配置陷阱**：实例内已有 2 条运行中的规则，数据来源分别是「设备状态」和「设备事件」——

| 规则名 | 数据来源 | 触发事件 | 对本方案是否有用 |
|---|---|---|---|
| `device.status23...` | 设备状态 | 设备状态变更 | ❌ 只转发上下线，不含业务数据 |
| `device.event23d...` | 设备事件 | 设备事件 | ❌ 只转发平台事件，不含业务数据 |

**业务流水（门架抓拍等）走的是「设备消息」或「设备属性」，必须新建规则**，不能复用这两条。

---

## 4. 三条路径对比

| | **路径 A：AMQP 拉取**（推荐） | **路径 B：边缘节点汇聚** | **路径 C：维持现状** |
|---|---|---|---|
| 链路 | 设备 → IoTDA → AMQP 队列 → 本地桥接 → Kafka | 设备 → 边缘节点 → 边缘应用 → Kafka | 模拟器 → Kafka |
| 是否真实走 IoTDA | **是**（完整云端链路） | 部分（数据面不过云） | 否 |
| 需要公网入口 | 否（本地主动连出） | 否 | 否 |
| 开发量 | 中（一个桥接服务） | 大（边缘应用 + 子设备配置） | 零 |
| 延迟 | 秒级 | 毫秒级 | 毫秒级 |
| 离线可用 | 否 | 是 | 是 |
| 阻塞点 | 免费单元是否开放数据订阅 | edgehub 封闭，需走模块注册 | — |
| 适用 | **生产接入 / POC 验证** | 边缘实时场景 | 压测造数 |

**推荐：路径 A 作为主线，路径 C 保留为压测造数通道。** 两者共用同一份契约、同一个 topic，可并存互不干扰——这也是契约设计的本意（`sourceSystem` 区分来源）。

路径 B 不建议现在做：edgehub 的模块认证机制意味着要开发一个走 IoT Edge SDK 的边缘应用，且子设备接入需要在云端逐台配置「边缘设备」，投入产出比在 POC 阶段不划算。

---

## 5. 推荐方案详细设计

### 5.1 目标架构

```
┌─────────────┐   MQTT/8883    ┌──────────────────┐   AMQP/5671    ┌──────────────┐
│  真实设备    │ ─────────────> │  IoTDA 实例       │ ─────────────> │ iotda-bridge │
│  或模拟器    │   (已验证 rc=0) │  e4f7c293dc      │  (本地主动拉)   │  (新服务)     │
└─────────────┘                └──────────────────┘                └──────┬───────┘
                                                                          │ 契约映射
                                                                          ▼
                                              ┌──────────────────────────────────┐
                                              │ Kafka  traffic.raw.v1            │
                                              └──────────────┬───────────────────┘
                                                             ▼
                                    ┌────────────────────────────────────────┐
                                    │ Flink ArchiveJob → Bronze → Silver → Gold│
                                    │ （零改动）                               │
                                    └────────────────────────────────────────┘
```

### 5.2 组件：`iotda-bridge`

**定位**：一个独立进程，职责单一——把 IoTDA 的流转数据翻译成契约信封，写进 Kafka。不做业务计算。

**为什么独立进程而不是塞进 Flink**：
- Flink 作业的 checkpoint/重启语义与 AMQP 长连接消费模型不匹配，混在一起会让「至少一次」的边界变模糊
- 桥接是 IO 密集、低吞吐（相对 Flink），独立部署便于单独重启
- 后续如果换成 IoTDA 规则引擎推送，只换桥接的输入侧，Flink 不动

**技术选型建议**：

| 选项 | 优点 | 缺点 | 建议 |
|---|---|---|---|
| Java 新 Maven 模块 `flink-trail-iotda-bridge` | 复用 `flink-trail-common` 的 `Json` / `TimeSupport` / `StateType`，契约实现与模拟器天然一致 | 增加模块 | **推荐** |
| Python 独立服务 | 开发快，`car-monit-lakehouse` 已有 Python 栈 | 契约实现要重写一份，与 Java 侧有漂移风险（T-12 三方对拍要管第四方） | 备选 |
| Go | 单二进制 | 同 Python，多一套实现 | 不建议 |

选 Java 的核心理由：`StateType` 枚举（8 类事件的 code / pointPrefix / ODS 表名 / 主键字段映射）已经固化在 `flink-trail-common` 里，Python 侧重写一遍必然漂移。

### 5.3 处理流程

```
AMQP 消费 → 解析 IoTDA 消息 → 识别事件类型 → 映射为信封 → 校验 → 写 Kafka
```

**① 消费**：AMQP 队列长连接，手动 ack。ack 时机放在 Kafka 写入成功之后——这样桥接崩溃时消息不丢（IoTDA 会重投），代价是可能重复，由下游按 `sourceKey` 去重。

**② 识别事件类型**：IoTDA 消息里的 `service_id`（物模型服务标识）→ `StateType`。

**③ 映射**：见 5.4。

**④ 校验**：用 `contracts/unified-platform/json-schema/raw-envelope.v1.schema.json` 校验。校验失败的消息进 DLQ（`traffic-invalid-dlq`），不能静默丢弃——这是 v1.4 的硬约束「原始事件可追溯」。

**⑤ 写 Kafka**：
- topic：`traffic.raw.v1`
- key：`plateKey`（保证同一车牌有序，与模拟器一致）
- producer 配置直接复用 `UnifiedProducer` 的：`acks=all` + `enable.idempotence=true` + `compression=lz4`

### 5.4 设备物模型设计

**产品划分**：建议**一个产品**「车辆轨迹采集设备」，8 个 service 对应 8 类事件。

理由：同一台门架设备可能同时上报抓拍和计费流水，拆成 8 个产品意味着同一物理设备要注册 8 次。

**service_id 与 StateType 对应**：

| service_id | StateType.code | ODS 表 |
|---|---|---|
| `GantryCapture` | GantryCapture | `ods_rt_szdn_snapshot_flow_addcode` |
| `StationCapture` | StationCapture | `ods_rt_szdn_snapshot_flow_stationcapture_addcode` |
| `ProvCapture` | ProvCapture | `ods_rt_szdn_snapshot_flow_provcapture_addcode` |
| `BorderWeighingCapture` | BorderWeighingCapture | `ods_szdn_province_border_vehicle_weight_newstructure` |
| `ServiceAreaCapture` | ServiceAreaCapture | `ods_cxzt_fwqlls` |
| `FeeRecord` | FeeRecord | `ods_lwzxsfsj_fee_records_01` |
| `FeeStationEnter` | FeeStationEnter | `ods_lwzxsfsj_fee_station_enter_01` |
| `FeeStationExit` | FeeStationExit | `ods_lwzxsfsj_fee_station_exit_01` |

**属性命名原则**：**直接用 ODS 列名做属性名**。例如门架抓拍上报的属性就是 `big_id` / `snapshottime` / `platenumber` / `gantrycode` / `laneid` / `lon` / `lat` …。

这样桥接层只需把 IoTDA 的 `properties` 整体搬进信封的 `payload`，**零重命名**。代价是属性名不符合 IoTDA 建议的驼峰风格——但 IoTDA 不强制，且这个代价远小于维护一张映射表。

### 5.5 字段映射表（IoTDA 消息 → 契约信封）

| 信封字段 | 来源 | 说明 |
|---|---|---|
| `schemaVersion` | 常量 `1` | — |
| `eventId` | `IOTDA:{sourceEventType}:{sourceKey}` | 与模拟器同构，保证跨源去重口径一致 |
| `sourceSystem` | 常量 `HUAWEI_IOTDA` | — |
| `sourceEventType` | `service_id` 映射（见 5.4） | — |
| `sourceKey` | 见下方「主键规则」 | 决定幂等 |
| `operation` | 常量 `INSERT`（属性上报）/ `UPDATE`（属性变更通知） | 按 IoTDA 消息类型区分 |
| `versionQuality` | 常量 `SOURCE_VERSION_UNKNOWN` | 真实设备同样无源端版本号 |
| `deviceId` | IoTDA 消息的 `device_id` | — |
| `eventTime` | IoTDA 消息的 `event_time`（UTC）→ 转 `+08:00` | 统一 `Asia/Shanghai` |
| `ingestTime` | 桥接接收时刻 | 必填，且必须 ≥ eventTime（契约 T004） |
| `plateRaw` | `payload.platenumber` | 原始车牌，未脱敏 |
| `plateGroupKey` | 车牌归一化结果 | 与 `PlateNormalizer` 口径一致 |
| `locationCode` | 门架/收费站/服务区编码 | 按事件类型取 `gantrycode` / `tollcode` / 服务区编码 |
| `direction` | `payload.direction` 或 `maindirection` | 布尔化 |
| `payload` | IoTDA `properties` 整体 | **零重命名** |
| `payloadHash` | 对 `payload` 做 JCS 规范化后 sha256 | 必须与 `tools/unified-platform/jcs.py` 同语义 |

**主键规则**（`sourceKey`，决定幂等）：

按 `StateType` 的主键字段取。枚举里已经定义了每类的主键：

| StateType | 主键字段 |
|---|---|
| GantryCapture | `datauuid` |
| ProvCapture | `guid` |
| ServiceAreaCapture | `datauuid` |
| StationCapture | `datauuid` |
| FeeRecord | `big_id` |
| FeeStationEnter | `id` |
| FeeStationExit | `id` |
| BorderWeighingCapture | `datauuid` |

> 门架抓拍的示例里用的是 `big_id`，而枚举里写 `datauuid` —— **这两处口径需要确认**，属于开工前必须澄清的点。

### 5.6 顺序与幂等

- **顺序**：Kafka key 用 `plateKey`，同一车牌落同一 partition，保证单车轨迹有序（与模拟器一致）
- **幂等**：`sourceKey` 是物理唯一键。IoTDA 至少一次投递 + 桥接 ack 时机导致的重复，由 Flink 侧按 `sourceKey` 去重（模拟器的 `dup-rate` 已经在验证这条路径）
- **乱序**：IoTDA 不保证跨设备顺序。迟到事件由 Flink 的水位 + 允许延迟处理，桥接不做排序（排序会把延迟放大）

### 5.7 模拟器改造（可选，但强烈建议）

给 `SimulatorCli` 加一个 `--mode=mqtt` 分支：

```
现有：produce → UnifiedProducer → Kafka（直连）
新增：produce → MqttDeviceProducer → IoTDA → AMQP → iotda-bridge → Kafka
```

复用 `TripPlanner` + `EventFactory`，只把最后的 sink 从 Kafka producer 换成 MQTT client（华为 IoTDA 的 MQTT 密钥鉴权已验证可用）。

价值：**没有真实设备也能端到端验证整条 IoTDA 链路**，且造出的数据时空自洽（模拟器已经有「同车牌时间线串行」「eventTime ≤ ingestTime」这些约束）。

成本：一个 `MqttDeviceProducer` 类 + 一个 CLI 分支，约 200 行。

### 5.8 全本机部署形态（单机开发 / 验证）

若 Kafka、Flink、桥接、存储全部跑在本机（WSL），**架构不变，仍是「IoTDA 云端 + 本地拉取」**——因为 IoTDA 本身无法本机化（私有化包需 16 台虚机、150 vCPU，已实测排除）。变化的是各组件地址与运行模式。

**拓扑**：

```
设备/模拟器 ──MQTT/8883(公网)──> IoTDA 云端 ──AMQP/5671(公网)──> iotda-bridge (WSL)
                                                                      │ localhost
                                                                      ▼
                                                          Kafka (WSL, host 网络)
                                                                      │ localhost
                                                                      ▼
                                                Flink local mini-cluster (WSL)
                                                                      │
                                                                      ▼
                                                Bronze/Silver 本地文件系统
```

**必须调整的 5 处**：

| # | 项 | 分布式口径 | 全本机口径 | 位置 |
|---|---|---|---|---|
| 1 | Kafka bootstrap | `kafka:9092` | `localhost:9092` | 桥接启动参数、`ArchiveJob --kafka.bootstrap` |
| 2 | Flink 运行模式 | standalone / on-yarn | **local mini-cluster**（`flink run -t local` 或 IDE 直跑） | `ArchiveJob` 启动方式 |
| 3 | Flink checkpoint 存储 | OBS / HDFS | `file:///opt/flink/checkpoints` | `state.checkpoints.dir` |
| 4 | Iceberg warehouse | OBS | `file:///opt/iceberg-warehouse` | `ArchiveConfig` 的 warehouse 配置 |
| 5 | 桥接部署位置 | 独立服务器 | **与 Kafka 同机**（WSL host 网络） | 无网络开销，端到端延迟≈0 |

**无需调整的**：契约、信封结构、`sourceSystem`、topic 名（`traffic.raw.v1`）、8 类事件的 `sourceKey` 规则、AMQP 拉取方向。**这些都是逻辑约定，与部署形态无关。**

**已验证的出网能力**（2026-12-14 实测）：

| 目标 | 端口 | 结果 |
|---|---|---|
| `e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com` | 5671 (AMQP/TLS) | ✅ TCP + TLSv1.2 握手成功 |
| 同上 | 5672 (AMQP 明文) | ❌ 不通（只开放 TLS，符合预期） |
| `e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com` | 8883 (MQTT/TLS) | ✅ TLSv1.3 握手成功 |

**资源预算**（WSL 当前 8 GB，可用 6.2 GB）：

| 组件 | 预估内存 | 说明 |
|---|---|---|
| Kafka 4.0 KRaft 单节点 | 1.0 – 1.5 GB | 已有容器 `kafka4.0`，直接启动 |
| Flink local (1 TaskManager / 2 slots) | 1.0 – 1.5 GB | 验证够用 |
| `iotda-bridge` | 0.2 – 0.3 GB | JVM 堆 256 MB 足够 |
| 边缘节点 hub + agent | 0.03 GB | 已在跑 |
| **小计** | **≈ 2.5 – 3.3 GB** | 剩余 3 GB 左右，安全 |

**建议先释放的资源**：`k3d-v3-*` 三节点集群占 **≈ 745 MB**，它是当初为验证「企业版边缘集群」起的，现已确定走专业版节点路径，用不上。停掉可把可用内存从 6.2 GB 提到约 7 GB。

```bash
k3d cluster stop v3        # 保留数据，可随时 start
# 或彻底删除：k3d cluster delete v3
```

**全本机的两个额外好处**：

1. **端到端延迟可精确测量**：桥接与 Kafka 同机，`ingestTime - eventTime` 基本就是「IoTDA 转发 + AMQP 投递」的真实耗时，没有本地网络噪声
2. **故障注入方便**：断网、杀 Kafka、改 topic，随时可做，不用协调环境

**全本机的一个开发顺序建议**：

桥接的 AMQP 消费部分不必等 IoTDA 队列建好再写。可以先用一个本地 MQTT broker（或直接用已验证的 dev001 设备连接）造几条消息落成本地 JSON 文件，把「IoTDA 消息 → 契约信封 → Kafka」这段映射逻辑跑通，最后再把输入侧从「本地文件/本地 MQTT」换成「AMQP 队列」。这样映射逻辑和 IoTDA 配置可以并行推进。

---

## 6. 实施步骤

### 阶段 0：可行性确认（0.5 天，必须先做）

1. 控制台确认免费单元是否开放「数据订阅 → AMQP 队列」
2. 若开放：创建队列，拿到接入点与凭据
3. 若不开放：**路径 A 降级**，改为「IoTDA 规则引擎 HTTP 推送到一台有公网 IP 的中转机 → 中转机转发本地 Kafka」，或者直接走路径 B

> 这一步不做完，后面全是空转。建议先花 10 分钟在控制台点一下。

### 阶段 1：设备侧接入（1 天）

1. 在产品 `6b1ecbdd7f2e6c302fb68a8c` 下定义 8 个 service 的物模型（属性名用 ODS 列名）
2. 模拟器加 `--mode=mqtt`，用 dev001 的凭据上报一条 `GantryCapture`
3. 在 IoTDA 控制台「设备详情 → 消息跟踪」确认收到，且 payload 结构正确

### 阶段 2：桥接服务（2 天）

1. 新建 Maven 模块 `flink-trail-iotda-bridge`
2. AMQP 消费 + 手动 ack
3. 契约映射 + schema 校验 + DLQ
4. Kafka producer（复用 `UnifiedProducer` 配置）
5. 单测：8 类事件各一条 golden 样本，断言产出的信封与 `contracts/unified-platform/examples/` 逐字段一致

### 阶段 3：联调验证（1 天）

1. 端到端：模拟器 MQTT → IoTDA → AMQP → Kafka → Flink ArchiveJob → Bronze
2. 对账：发 N 条，Bronze 落 N 条，`sourceKey` 无重复无丢失
3. 异常注入：断网、重复投递、畸形 payload，确认进 DLQ 不丢

### 阶段 4（可选）：与现有造数并行

模拟器 `produce` 模式继续跑 `device-raw-data` 做压测，`mqtt` 模式跑 `traffic.raw.v1` 做真实链路验证，两者并存。

---

## 7. 验证方法

**单条链路追踪**（最关键的一条）：发一条带唯一标记的事件，逐跳确认：

```bash
# 1. 桥接是否收到
grep "<marker>" bridge.log

# 2. Kafka 是否落盘
kafka-console-consumer --topic traffic.raw.v1 --from-beginning | grep "<marker>"

# 3. 信封是否合法
python3 tools/unified-platform/validate_events.py <(echo '<envelope>')

# 4. Bronze 是否归档
# 查 Iceberg 表按 eventId 过滤
```

**对账口径**：
- 条数：IoTDA 消息跟踪计数 == Kafka 条数（去重后）== Bronze 行数
- 字段：`payload` 逐字段与设备上报一致（零重命名，可直接 diff）
- 时间：`eventTime` 为设备采集时间，`ingestTime` 为桥接收到的时刻，两者差值应等于端到端延迟

---

## 8. 风险与回退

| 风险 | 影响 | 处置 |
|---|---|---|
| 免费单元不支持 AMQP | 路径 A 不可行 | 阶段 0 先确认；退到「公网中转」或路径 B |
| 免费单元有消息速率/条数上限 | 无法压测 | 压测仍用模拟器直连 Kafka，IoTDA 只做功能验证 |
| 免费单元有保留期（如 7 天） | 长期不可用 | 明确这是 POC，生产需付费实例 |
| 设备物模型属性名用 ODS 列名不符合 IoTDA 风格 | 可读性差 | 接受。换来桥接层零映射表 |
| `sourceKey` 主键口径在枚举与样本间不一致 | 幂等失效 | 开工前澄清（见 5.5 末尾） |
| 桥接重复消费 | 数据重复 | 下游按 `sourceKey` 去重，模拟器 `dup-rate` 已在验证 |
| topic 写错 | 数据进不了链路 | 固定写 `traffic.raw.v1`，与 `ArchiveConfig` 默认值一致 |

**回退**：桥接是旁路组件，停掉它即回到「模拟器直连 Kafka」的现状，不影响任何现有链路。

---

## 9. 开工前必须澄清的 4 件事

1. ~~**免费单元是否开放数据订阅（AMQP）**~~ —— ✅ **已确认支持**，路径 A 可行。剩余问题是「免费单元的消息速率/条数上限」，影响的是能否压测，不影响功能验证
2. **`sourceKey` 主键口径** —— `StateType.GANTRY_CAPTURE` 写的是 `datauuid`，但 golden 样本用的是 `big_id`
3. **目标 topic** —— 建议统一 `traffic.raw.v1`，需确认 `device-raw-data` 是否还有消费方
4. **是否有真实设备** —— 有则阶段 1 直接用真实设备；没有则必须先做模拟器 `--mode=mqtt`

---

## 附：本次分析的关键证据

| 结论 | 证据来源 |
|---|---|
| 模拟器伪造 IoTDA 身份 | `UnifiedProducer.java:92` |
| 8 类事件属于 HUAWEI_IOTDA | `contracts/unified-platform/index.json` count=12 |
| 信封必填 9 项 | `json-schema/raw-envelope.v1.schema.json` required 数组 |
| payload 用 ODS 列名 | `EventFactory.addGantryCapture()` 逐字段 put |
| Flink 消费 traffic.raw.v1 | `ArchiveConfig.java:104` 默认值 |
| edgehub 拒绝外部客户端 | 实测 4 种身份均 `CONNACK rc=5` |
| 边缘节点是 IoTDA 设备 | `sys-edge-hub` 容器 env：`device_id=1329652736215756800` |
| 设备接入可用 | dev001 `CONNACK rc=0`，已订阅命令主题 |
