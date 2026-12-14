# 复现脚本集

> 配套文档：[../01-安装与验证全过程.md](../01-安装与验证全过程.md)

所有脚本设计为**幂等、可重复执行**，只做读操作或明确声明的写操作。建议在 WSL 内执行：

```bash
wsl -d openEuler-24.03-LTS-SP4 -- bash -lc 'cd /mnt/d/work/IdeaProjects/car-monit-api && bash docs/iotda/scripts/00-env-check.sh'
```

## 脚本清单

| 脚本 | 作用 | 需要凭据 | 会改环境 |
|---|---|---|---|
| `00-env-check.sh` | 环境基线检查：OS/内存/磁盘/Docker/出网/工具链 | 否 | 否 |
| `01-mqtt-device-probe.py` | MQTT 设备接入验证：算法自检 → TLS → CONNACK → 订阅 → 上报 | 是 | 否 |
| `02-edge-install.sh` | 边缘安装包下载 + 验签 + 解压，并打印下一步 | 否（需预签名 URL） | 是（写 /tmp） |
| `03-verify-edge-node.sh` | 边缘节点状态：daemon/容器/socket/云边通道/节点类型 | 否 | 否 |
| `04-app-deploy-verify.sh` | 应用远程下发验证：托管容器识别 + 时间线 + 配额 | 否 | 否 |
| `05-amqp-port-probe.py` | 出网端口探测：设备侧 8883 / 应用侧 5671 | 否 | 否 |
| `06-collect-evidence.sh` | 一键跑全套并归档到 `evidence/<时间戳>/` | 是（MQTT 项） | 否 |
| `07-e2e-verify.sh` | **端到端联调**：预检 → 起桥接 → 灌数 → 统计 Kafka 增量 | 是（AMQP + 设备） | 是（写 /tmp 日志） |

## 快速开始

**只想知道环境能不能用**：

```bash
bash docs/iotda/scripts/00-env-check.sh
```

**验证设备能否接入**（凭据走环境变量，避免进 shell history）：

```bash
export IOTDA_DEVICE_ID='<你的 deviceId>'
export IOTDA_DEVICE_SECRET='<你的 secret>'
python3 docs/iotda/scripts/01-mqtt-device-probe.py --subscribe --publish
```

**收集全套证据**：

```bash
bash docs/iotda/scripts/06-collect-evidence.sh
```

**跑通整条数据链路**（设备 → IoTDA → AMQP → 桥接 → Kafka）：

```bash
export IOTDA_AMQP_HOST='<控制台上的 AMQPS 接入地址>'
export IOTDA_ACCESS_KEY='<预置接入凭证 accessKey>'
export IOTDA_ACCESS_CODE='<预置接入凭证 accessCode>'
export IOTDA_DEVICE_ID='<deviceId>'
export IOTDA_DEVICE_SECRET='<设备密钥>'

# 先只做预检，确认环境与 jar 都就绪
bash docs/iotda/scripts/07-e2e-verify.sh --precheck-only

# 正式跑（默认 5 趟行程，Kafka sink）
bash docs/iotda/scripts/07-e2e-verify.sh

# 没有 Kafka 时，先只验证「AMQP 通不通、字段对不对」
bash docs/iotda/scripts/07-e2e-verify.sh --sink=stdout --trips=2
```

详细判读口径见 [../04-数据链路联调手册.md](../04-数据链路联调手册.md) §4。

## 凭据约定

**设备密钥不入库。** 本仓库曾因公开仓库暴露明文凭据出过事故（`docs/v3/review/09-public-repo-hardening.md`），
所以脚本刻意不提供默认密钥，必须显式传入：

| 环境变量 | 含义 | 默认 |
|---|---|---|
| `IOTDA_HOST` | 设备侧接入点 | `e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com` |
| `IOTDA_PORT` | 端口 | `8883` |
| `IOTDA_DEVICE_ID` | 设备 ID | `6b1ebd29cbb0cf6bb9a07e1f_dev001` |
| `IOTDA_DEVICE_SECRET` | 设备密钥 | **无默认值，必填** |
| `IOTDA_AMQP_HOST` | 控制台上的 AMQPS 接入地址（推荐，桥接自动补全） | 三选一必填 |
| `IOTDA_AMQP_URL` | 完整连接串（自己拼好则原样使用） | 三选一必填 |
| `IOTDA_UUCID` | 独立域名 ID，用于拼 `{uucid}.iot-amqps.{region}` | 三选一必填 |
| `IOTDA_ACCESS_KEY` | 预置接入凭证 accessKey | **无默认值，必填** |
| `IOTDA_ACCESS_CODE` | 预置接入凭证 accessCode | **无默认值，必填** |

设备密钥从 IoTDA 控制台「设备详情 → 接入信息」获取；AMQP 三项从「实例详情 → 预置接入凭证」与
「总览页」获取。接入点与设备 ID 不是敏感信息，可以入库；其余走环境变量。

> 未设置 `IOTDA_DEVICE_SECRET` 时，`01` 会直接报错退出（退出码 2），`06` 会跳过 MQTT 项并标记 SKIPPED。

## 脚本里的关键断言

复现时如果结果与文档不一致，优先看这几条断言：

1. **`01` 的 CONNACK 必须 rc=0**。rc=4 有四种常见原因（接入点错、算法反了、时间戳格式错、密钥失效），脚本会逐条打印排查方向。
2. **`03` 的 `node_type` 必须是 `standard`**。如果是 `basic`，说明装的是基础版，不能跑容器应用。
3. **`04` 的容器必须带 `iot-edge-module-label`**。没有这个 label 说明是本地手工 `docker run` 出来的，不能证明云端下发。
4. **`05` 的 5671 必须通**。不通则 AMQP 数据订阅路径不可行。

## 已知环境依赖

| 依赖 | 用途 | 缺失影响 |
|---|---|---|
| `docker` | 边缘运行时与应用容器 | 无法做边缘验证 |
| `python3` | 探针脚本 | 01/05 无法运行（00 的出网检查也会跳过） |
| `openssl` | 安装包验签 | 无法验签（脚本会 WARN 并继续） |
| `wget` | 下载安装包 | `dnf install -y wget` |
| `curl` | HTTP 可达性检查 | 04 的第 4 步跳过 |
| `helm` / `kubectl` | 仅企业版集群路径需要 | 本方案（专业版节点）不需要 |

## 脚本没有覆盖的部分

这些必须在控制台人工操作，脚本无法代劳：

- 注册节点、生成安装命令（一次性 token）
- 创建应用模板 / 应用版本 / 部署到节点
- 创建 AMQP 队列与数据转发规则
- 在「设备详情 → 消息跟踪」核对上行数据

对应的人工步骤见 [../01-安装与验证全过程.md](../01-安装与验证全过程.md) 第 4 章。
