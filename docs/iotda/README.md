# IoTDA / MQTT 接入验证

> 公有云 IoTDA + WSL 边缘节点的实际安装与验证记录。
> 与既有的 [../IoTDA部署与接入说明.md](../IoTDA部署与接入说明.md) 互补：那份讲**私有化 FusionCube 部署**（16 台虚机、150 vCPU），这份讲**公有云实例 + 单机 WSL** 怎么跑通。

---

## 一页纸结论

| 验证目标 | 结论 | 关键指标 |
|---|---|---|
| MQTT 设备接入 | ✅ 通 | `CONNACK rc=0`，`SUBACK QoS=1` |
| 边缘节点安装（专业版） | ✅ 通 | `node_type=standard`，hub/agent 均 Up |
| 边缘应用远程下发 | ✅ 通 | 云端点部署 → 容器 Up，**196 ms** |
| AMQP 数据订阅出网 | ✅ 通 | 5671 TLSv1.2 握手成功 |
| 桥接服务 `iotda-bridge` | ✅ 完成 | 95 个单测通过，契约字段全覆盖 |
| 模拟器 IoTDA 上报 | ✅ **实测** | 86 条全 PUBACK，0 失败 |
| 桥接写 Kafka | ✅ **实测** | Windows→WSL Kafka 205 条，0 失败 |
| AMQP 消费（第 ②③ 段） | ✅ **实测** | `received=172 mapped=172 sent=172 dlq=0` |
| 端到端契约校验 | ✅ **实测** | 172 条：9 项必填 / T004 / 8 类事件全覆盖 |

---

## 文档导航

| 文档 | 读它的场景 |
|---|---|
| [01-安装与验证全过程.md](01-安装与验证全过程.md) | 想了解每一步怎么做的、踩了哪些坑、根因是什么 |
| [02-任务现状.md](02-任务现状.md) | 想知道现在到哪一步了、下一步做什么 |
| [03-交接文档.md](03-交接文档.md) | 刚接手，想知道环境怎么恢复、有哪些坑不能踩 |
| [04-数据链路联调手册.md](04-数据链路联调手册.md) | 要把设备数据接到 Kafka，逐跳验证与排障 |
| [scripts/README.md](scripts/README.md) | 想直接跑脚本复现 |
| [../plan/IoTDA数据源接入-整合方案.md](../plan/IoTDA数据源接入-整合方案.md) | 想把 IoTDA 接进 `traffic.raw.v1` 数据链路 |

---

## 目录结构

```
docs/iotda/
├── README.md                      本文件
├── 01-安装与验证全过程.md          完整过程记录（主文档）
├── 02-任务现状.md                  逐项状态与待办
├── 03-交接文档.md                  接手须知与已知坑
├── 04-数据链路联调手册.md          桥接 + 模拟器 + 逐跳验证
├── scripts/                       复现脚本（7 个）
│   ├── README.md
│   ├── 00-env-check.sh            环境基线检查
│   ├── 01-mqtt-device-probe.py    MQTT 设备接入验证
│   ├── 02-edge-install.sh         边缘安装包下载 + 验签
│   ├── 03-verify-edge-node.sh     边缘节点状态验证
│   ├── 04-app-deploy-verify.sh    应用远程下发验证
│   ├── 05-amqp-port-probe.py      出网端口探测
│   ├── 06-collect-evidence.sh     一键收集全套证据
│   └── 07-e2e-verify.sh           端到端联调（预检→起桥接→灌数→核对）
└── evidence/
    └── 20261214-020123/           本次证据包（5 项全 PASS）
        ├── 00-INDEX.md
        ├── 01-env-check.txt
        ├── 02-mqtt-probe.txt
        ├── 03-edge-node.txt
        ├── 04-app-deploy.txt
        └── 05-port-probe.txt
```

---

## 30 秒上手

```bash
wsl -d openEuler-24.03-LTS-SP4
cd /mnt/d/work/IdeaProjects/car-monit-api

# 环境是否就绪
bash docs/iotda/scripts/00-env-check.sh

# 设备能否接入（密钥从控制台取，不入库）
export IOTDA_DEVICE_SECRET='<设备密钥>'
python3 docs/iotda/scripts/01-mqtt-device-probe.py --subscribe

# 边缘节点是否正常
bash docs/iotda/scripts/03-verify-edge-node.sh

# 整条数据链路是否通（需 AMQP 凭证，见 04 手册 §2）
bash docs/iotda/scripts/07-e2e-verify.sh --precheck-only
```

---

## 三条最容易踩的坑

1. **接入点用错** → 必须用实例专属接入点（`{instance}.st1.iotda-device.*`），共享接入点不认专属实例设备，报 `rc=4`。
2. **密码算法反了** → `HMAC(key=时间戳, msg=secret)`，不是反过来，写错也报 `rc=4`。
3. **边缘产品线走错** → `node_type=standard` 走「边缘节点 → 应用管理」，**不要**去「边缘集群 → 应用模板」传 chart。

数据链路上还有第四条：**AMQP 接入地址不要手工拼**。控制台「应用接入 → AMQPS (5671)」那行
显示的就是完整接入地址，整行复制给 `IOTDA_AMQP_HOST` 即可，桥接会自动补 `amqps://`、端口和
三个固定参数。手拼最容易漏 `amqp.vhost=default`。

---

## 与数据链路的关系

```
设备 ──MQTT/8883──> IoTDA ──AMQP/5671(amqp-mqtt-raw-data)──> 桥接 ──> Kafka traffic.raw.v1 ──> Flink
```

造数模拟器 `flink-trail-simulator` 已经在伪造 IoTDA 身份（`sourceSystem=HUAWEI_IOTDA`），
契约里 12 个来源有 8 个属于 `HUAWEI_IOTDA.*`。所以真实数据只要产出同构信封，
**Flink 侧零改动**。

桥接服务 `flink-trail-iotda-bridge` 已完成，模拟器也补了 `--mode=iotda`（经真实 IoTDA 上报）。
两端各自实测通过，**只差 AMQP 接入凭证就能合起来跑**——见
[04-数据链路联调手册.md](04-数据链路联调手册.md)。
