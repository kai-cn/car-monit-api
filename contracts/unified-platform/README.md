# 事件契约（生成产物，请勿手改）

本目录由 `tools/unified-platform/gen_contracts.py` 从
`docs/unified-platform/appendix/D-来源注册表.json` 生成。

## 改契约的正确顺序

1. 改注册表（`D-来源注册表.json`）或 `02-统一事件模型与湖仓数据契约.md`
2. 重新生成：`python3 tools/unified-platform/gen_contracts.py`
3. 跑校验：`python3 tools/unified-platform/validate_events.py --selftest`
4. 提交注册表与产物；CI 会用 `--check` 拦截"改了注册表没重新生成"

直接改本目录下的 JSON 会在下一次生成时被覆盖，且 CI 漂移检测会失败。

## 目录

| 路径 | 内容 |
|---|---|
| `json-schema/raw-envelope.v1.schema.json` | 02 §2 统一信封，所有来源共用 |
| `json-schema/standard-event.v1.schema.json` | 02 §3 StandardEvent，Silver 层契约 |
| `json-schema/source/<系统>.<事件>.schema.json` | 单来源约束：sourceSystem/sourceEventType 常量、允许的 operation、payload 必含主键列 |
| `examples/<系统>.<事件>.json` | golden 最小样本，用于生产者自测与消费者回归 |
| `index.json` | 来源清单与产物索引 |
| `MANIFEST.sha256` | 产物指纹，用于发现未提交的重新生成 |

## 关于 examples

样本**只填注册表明确声明的字段**（主键、业务时间、车牌、方向），
其余业务字段没有编造。它用于验证"信封结构 + 注册表约束"，
不代表完整业务报文，也不得作为字段全集反推给上游。

真实字段全集以各来源的 ODS DDL 与原始报文为准，见
`docs/unified-platform/appendix/B-字段映射与兼容矩阵.csv`。
