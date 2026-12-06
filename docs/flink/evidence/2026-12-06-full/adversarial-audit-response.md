# 对抗性独立审核 → 自测修复记录（2026-12-06 夜）

独立红队审核 tollname ES 闭环，逐条复验，结论如下。所有"实测"均在本沙箱（ES/PG 容器）真跑。

| 编号 | 级别 | 审核发现 | 复验结论 | 处理 |
|---|---|---|---|---|
| P1-1 | P1 | `es-admin --sync-mapping` 对读别名 PUT mapping 必然失败 | **前提不成立**：实测 `GET /trail-fitting-v2-*` 只返回 4 个月索引、不含别名；别名 PUT mapping 也成功（传播到所有目标）。但顺序问题（先补映射后建索引）确实存在 | **已修**：改用 `_cat/indices/{pattern}?h=index&expand_wildcards=open` 只取真实索引；syncMappings 移到建索引/挂别名之后 |
| P1-2 | P1 | `external_gte` 相等版本覆盖，可丢失 CDC/repair 新数据 | **成立**：实测相等 version=100 写回返回 `result:updated`、seq_no 递增；`if_seq_no` CAS 会走内部版本自增、破坏 `sourceSeq` 对账口径，不可用 | **已修**：新增 `--live-guard`（写前 `_mget` 复核版本，变了就跳过计 conflict）。默认 off（离线补字段无需），文档写明运维约束 |
| P1-3 | P1 | DB LIKE 的 `%`/`_` 是通配符、ES wildcard 是字面字符，不等价 | **成立**：`escapeWildcard` 只转义 `*?\`；降级 `qw.like()` 不转义 `%_`。本轮 tollname 从 MySQL 切到 ES 后首次线上生效 | **已修**：降级路径改 `applyLike`（`likePattern` 把 `%/_/\` 字面化 + `ESCAPE '\'`）；PG 实测正常词 481,624 不变、字面下划线 0 命中；补单测 |
| P2-2 | P2 | 已有空数组 `route_tolls:[]` 被当"已派生"跳过 | **成立** | **已修**：`alreadyDerived()` 判空（null/空串/空集合都算未派生），补单测 |
| P2-4 | P2 | `ES_ONLY_FIELDS` 注释与实现矛盾 | **白名单正确**（DB 无对应列），但注释误写"无生产者" | **已修**：注释改为"有生产者、DB 无对应列"，`compareFields` javadoc 同步 |
| P2-5 | P2 | API 单测因根 pom `skipTests=true` 默认不运行 | **成立**，但属项目既有全局配置（`suspicious-sync-security.yml` 同样受影响） | **残留**：改全局 pom 会影响所有 CI 的 `-DskipTests package`，风险大于收益；证据用显式 `-DskipTests=false` 运行并留档 |
| P2-1/3 | P2 | 失败无 DLQ / 断点续跑；409 不重投 | 部分成立 | **残留**：离线工具，失败/冲突计数已记录且可重跑；DLQ/断点续跑属增强，非本轮阻断项 |
| P2-6 | P2 | 核心并发/版本逻辑零单测 | 成立 | **部分修复**：新增 `alreadyDerived`/`likePattern` 单测；scroll/version 写回路径需 ES 集成环境，靠真机压测证据覆盖 |
| P3-1 | P3 | "99 tests" 数字拼凑 | **成立**：实际 surefire XML 统计 search-sync=12（非 7）、另有 cdc=10 被漏 | **已修**：更正为 Flink **105**（含审核修复新增 1）+ API **4**，重生成 `tollname-unit.txt` |
| P3-2 | P3 | derive 日志为拼接稿、月份顺序乱 | 成立 | **已修**：按月度顺序重写，标注实际工具输出与合计 |
| P3-3 | P3 | 同行语句退化（`{` 与首语句同行） | 成立，风格问题 | **残留**：不影响功能，未纳入本轮（避免大面积格式 diff） |
| P3-4 | P3 | `route_tolls` 派生硬编码、未进 `passthroughFields` 注册表 | 设计取舍：派生字段由 `tollNames()` 单一实现、CDC 与回灌共用，非透传字段 | **残留**：当前单一实现点已保证一致，注册表化属后续重构 |
| P3-5 | P3 | 历史路径 `BillionLevelQueryService` / `ElasticsearchQueryService` 仍用默认 `zdata_trail_fitting`，tollname 未翻译 | 成立，但 06 文档已声明「未纳入本轮」 | **残留（上轮记录遗漏，本轮补记）**：属改造范围外，非本轮闭环引入 |

**汇总**：14 条发现中 **已修 7**（P1-1/2/3、P2-2、P2-4、P3-1、P3-2）、**部分修复 1**（P2-6）、
**残留 6**（P2-1、P2-3、P2-5、P3-3、P3-4、P3-5）。**审核发现未全部修复**；残留项不影响
代码验证点 `03c49c19` 的 CI 与实测结论，但需按 06 §15.9 的优先级继续处理。

## 审核会话自身副作用
- 为验证 P1-1 对 `trail-fitting-v2-read` 别名 PUT 了一个 `__probe__` keyword 字段（仅 mapping 定义，0 文档持有，模板中无此字段）。对查询/对账/写入无影响；真库重新下发模板不会带回。记录在案。

## 修复后验证
- Flink 105 单测 + API 4 单测全绿（见 tollname-unit.txt）
- P1-3 PG 实测：正常词 481,624 命中不变、字面下划线 0 命中（与 ES 对齐）
- 未改动任何生产数据/版本号；`--live-guard` 默认关闭，存量补齐结果不变
