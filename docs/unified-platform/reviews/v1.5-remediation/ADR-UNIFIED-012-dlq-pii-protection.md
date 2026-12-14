# ADR-UNIFIED-012：DLQ 原始 payload 与 Kafka key 必须受 PII 保护

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：Bronze 归档 DLQ
- 影响级别：P1 隐私与合规

## 背景与根因

原 `build_record()` 将 Kafka 原始消息直接 base64 写入 DLQ，同时保存可读 `rawPreview` 和 UTF-8 `key`。Base64 不是加密；消息 payload 和 Kafka key 可能包含车牌、位置、设备与通行记录。事件在契约解析前就可能被拒收，因此 Bronze 的 AES-GCM 保护并不会覆盖这些 DLQ 数据。

## 决策

1. 原始 payload 与 Kafka key 一起封装后，使用与 Bronze 相同的 `PayloadProtector` 保护。
2. DLQ 不再写明文 Kafka key；只保留 key 的 SHA-256 指纹用于排障关联。
3. 删除可读 `rawPreview`，字段保留为 null，避免日志/看板直接展示 PII。
4. 记录 `rawProtection` 和 `rawSchemaVersion`，使离线授权重放工具能够识别保护模式和版本。
5. 生产配置已强制 `LAKEHOUSE_PAYLOAD_MODE=aesgcm`；开发环境 gzip 只用于压缩，不构成保密保护。

## 重放格式

`rawB64` 解码后是 PayloadProtector 的输出；经授权使用对应 key version 解封后得到 JSON，其中 `rawB64` 是原始 Kafka value 的 Base64，`keyB64` 是原始 Kafka key 的 Base64 或 null。禁止在普通日志中输出解封后的内容。

## 验证

新增回归测试确认 DLQ 不再包含 rawPreview 明文或 key 明文，并能通过测试 protector 解封后恢复原始非法消息字节。
