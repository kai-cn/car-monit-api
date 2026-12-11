# CHANGELOG · unified-contract

语义化版本。**行为变更必须在这里留一行**：这个 jar 同时被 API 与 Flink（均为 JDK 21）
加载，哈希或判定一变，两侧对账立刻失败，而失败现场看不出是哪次升级引起的。

## 1.0.0 — 2026-12-12（T-01 / T-12；字节码随 T-00b 升至 Java 21 / major 65）

首个可用版本，替代 `0.1.0-skeleton`。

### 新增

- `json/`：严格 RFC 8259 解析器与不可变 `JsonValue` 树，零依赖，深度上限 512。
- `jcs/`：RFC 8785 规范化。键按 UTF-16 code unit 排序；数字按 ECMAScript
  `Number::toString`（最短往返 + ES 定点/指数阈值）；拒绝 NaN/Infinity、非字符串键、
  孤立代理。
- `hash/`：`payloadHash` 五字段（`sourceSystem/sourceEventType/sourceKey/operation/payload`）
  规范化后 SHA-256，输出 `sha256:<hex>`。
- `validate/`：信封校验 S001–S003、E001–E008、V001/V002、T001–T006、H001–H003、P001/P002，
  与 Python `validate_events.py` 同名同义。
- `cli/ParityCli`：NDJSON 进 / NDJSON 出，供跨语言对拍与 Flink 侧自证。

### 与 Python 权威实现的差异（有意为之）

| 项 | 本实现 | Python `jcs.py` / `validate_events.py` |
|---|---|---|
| `NaN`/`Infinity` 字面量 | 解析层直接拒绝 | `json.loads` 接受，规范化层拒绝 |
| JSON Schema（S004/S005） | 不做 | 做，且依赖 `jsonschema` |
| 主键为布尔时的文本化 | `true/false` | `True/False` |

前两项是边界划分，第三项在注册表里不会出现（主键列均为字符串）。

### 验证

- `mvn -pl unified-contract test`（JDK 21）：52 个用例，含 20 个 RFC 向量与 3 处"改坏必红"元测试。
- `pytest tools/unified-platform/tests/test_contract_parity.py`：12 个用例，
  1 万随机双精度 + 3 千嵌套结构零差异，16 个负向样本判定与码一致。

### 未做（交接）

- Flink 侧声明依赖：归 T-05（ADR-062 要求连同 CI 构建顺序一起改）。
- API 侧接入：归 T-02/T-03，需要 Spring 容器与 UUM 联调环境。
