# 可疑车辆内部同步 HMAC 配置

## 适用范围

本协议用于 `car-monit-api` 向 `car-monit-backend` 推送 Redis 中的可疑车辆轨迹数据：

- 发送端：`SysUtilServiceImpl.syncSuspiciousCarDB()`
- 接收端：`POST /manager/suspicious/syncSuspiciousCarTask`

该接口是服务间内部接口，不使用浏览器用户的登录 Token 代替服务身份认证。

## 必需配置

在 **API 和 Backend 两边**注入同一个高熵共享密钥：

```bash
openssl rand -hex 32
```

将生成的 64 位十六进制字符串分别写入两套服务的密钥管理系统或部署环境变量：

```text
SUSPICIOUS_SYNC_SECRET=<same-64-hex-secret-on-both-services>
```

不得把真实密钥提交到 Git、写入 application.yml、日志或请求体。少于 32 个字符的密钥会被拒绝；未配置时发送端 fail-fast，接收端 fail-closed。

Backend 可通过以下可配置项调整时间窗口，默认 5 分钟：

```text
SUSPICIOUS_SYNC_ALLOWED_CLOCK_SKEW_MS=300000
```

接收端允许的配置范围为 1ms 至 1 小时。生产环境应保持两台服务的系统时钟由 NTP 同步。

## 请求协议

请求体包含：

- `timeStamp`：Unix 毫秒时间戳；
- `requestId`：每次请求新生成的 UUID；
- `payload`：发送端 Fastjson2 序列化出的轨迹列表 JSON 字符串；
- `signature`：小写十六进制 HMAC-SHA256。

签名输入严格为以下 UTF-8 文本（不包含额外空格或换行）：

```text
<timeStamp>\n<requestId>\n<payload原文>
```

HMAC 密钥来自两端的 `SUSPICIOUS_SYNC_SECRET`，不会出现在请求体中。接收端先验证时间窗和 HMAC，再通过 Redis `SET NX` 原子登记 requestId；同一 UUID 只能成功处理一次。只有签名通过且 nonce 首次登记成功后，接收端才会解析 payload 并进入业务写入。

## 升级顺序

旧协议 `SHA1(signatureKey + timeStamp)` 已不再作为认证回退路径，因为 signatureKey 原本由请求方自行提供，任何人都能伪造。新旧协议不能混合部署。

1. 为 API 和 Backend 生成并配置同一个 `SUSPICIOUS_SYNC_SECRET`。
2. 确认两边部署配置和时间同步已生效。
3. 在维护窗口内协调升级 API 与 Backend，确保接收端 HMAC 验证和发送端新请求格式同时启用。
4. 发起一次受控同步，确认响应成功且 Backend 已写入数据。
5. 轮换密钥时再次协调两边同时更新；不要通过重新开放旧 SHA1 协议过渡。

如果密钥未配置、签名错误、时间戳超窗、nonce 重复或 Redis nonce 存储失败，接收端会拒绝请求，不执行同步。
