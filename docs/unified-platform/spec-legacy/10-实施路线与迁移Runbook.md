# 10. 实施路线、迁移 Runbook 与门禁

> **谱系声明（v1.3）**：本文属 2026-12-10 的 `spec` 谱系（v1.0-spec），仅作为接口矩阵、契约与工具链的来源保留。架构、保留期、容量与成本口径**一律以 [v1.3 基线](../README.md) 与 [v1.0/](../v1.0/00-README.md) 为准**；本文架构结论不再维护。


- 版本：v1.0
- 日期：2026-12-11
- 目的：把架构转成**可排期、可灰度、可回滚**的执行计划；每个业务域都有 Owner、开关、阈值、回滚命令和退出条件
- 关联：[03 迁移 Spec](./03-digital-brain-portal接口迁移Spec.md)、[04 验收](./04-生产部署安全与验收Spec.md)、[05 ADR](./05-ADR与待决事项.md)、[08 决策记录](./08-对抗审核缺陷修复决策记录.md)

---

## 1. 双轨策略

```mermaid
flowchart LR
  subgraph A[Track A · 在线服务化]
    A0[P0 基线/安全] --> A1[P1 契约/权限]
    A1 --> A2[P2 身份桥/导出/调度/ES 门禁]
    A2 --> A3[P3 单域灰度]
    A3 --> A4[P4 扩面]
  end
  subgraph B[Track B · 湖仓]
    B0[P0 平台 POC] --> B1[P1 Bronze 影子]
    B1 --> B2[P2 Silver/Gold]
    B2 --> B3[P3 StarRocks 服务]
    B3 --> B4[P4 双跑/签字]
  end
  A1 -.共享契约.-> B1
  B4 -.Gold 上线.-> A3
```

**原则**：

- Track A 不依赖湖仓即可上线（API 代理化、权限、导出审批、ES 门禁）。
- Track B 不阻塞 Track A 发布；两条轨道共享契约、身份和指标注册表。
- 只有当 Track B 的 Gold 通过双跑签字后，Track A 的指标类页面才切到新数据源。

---

## 2. 阶段与门禁

| 阶段 | 周期（相对） | 目标 | 交付物 | 退出条件 |
|---|---|---|---|---|
| P0 基线 | W0–W2 | 生产基线、安全、所有权 | As-Is 清单、凭据轮换、452 矩阵、Owner 清单 | 矩阵 100%、Secret Scan 通过 |
| P1 契约 | W2–W6 | 事件/字段/指标/身份契约 | Registry JSON、字段映射、Metric Registry、OpenAPI、UUM 契约 | 契约测试通过、业务初签 |
| P2 在线服务化 | W6–W14 | 身份桥、导出审批、调度选主、ES 门禁 | BFF JWT、approvalToken、leader_epoch、ES activate | MVE-3/5/6/7 |
| P3 Bronze 影子 | W8–W16 | 归档权威、对账 | Bronze 表、offset 对账、`pre_bronze_gap` | MVE-1/11 |
| P4 Silver/Gold | W14–W24 | 标准化、指标、StarRocks | DWD/DWS、materializer、双跑报告 | 差异达标、业务签字 |
| P5 单域灰度 | W20–W28 | 收费或综合大屏 | Adapter、灰度记录、回滚演练 | 30 天无未解释差异 |
| P6 扩面/清退 | W28+ | 逐域扩面、旧链路下线 | 下线审批、消费者盘点 | 旧链路 0 调用 |

> 周期是相对估算，不是承诺；以实际资源与现场为准。

---

## 3. 域级 Runbook 模板

每个域必须填一张，缺项不得进入灰度。

```yaml
domain: toll            # toll | bigscreen | traffic | service_area | video | maintenance
owner: <姓名/团队>
scope: <页面/接口清单>
prerequisites:
  - <依赖的 API/指标/权限>
switches:
  portal.adapter.toll.mode: off   # off | shadow | gray | on
  portal.metrics.toll.mode: off
gray:
  steps: [5%, 25%, 50%, 100%]
  dwell: 3d
  cohort: <按管理中心/用户/页面>
observe:
  - api_p95, error_rate, freshness, degrade_count, empty_rate
  - metric_diff: {count: 0, amount_fen: 0, ratio_pp: 0.01, topn_set: 0.99}
rollback:
  trigger: <阈值>
  action: <开关命令>
  verify: <回滚后检查>
exit:
  - 30d 无未解释差异
  - 旧依赖 0 调用
  - 业务签字
```

### 3.1 收费域（建议首个）

| 项 | 内容 |
|---|---|
| 范围 | `TollageController`（14）、`TollCloudController`（5）、`WindowTollController`（2）、`TollCacheController`（5）、`ScreenTollController`（6） |
| 依赖 | Gold `dws_toll_fee_daily`、`dws_toll_station_traffic_5m`；API `/portal/metrics/toll/summary`、`/traffic/rank`；明细 `/base/feerecords/list` |
| 开关 | `portal.adapter.toll.mode`、`portal.metrics.toll.mode` |
| 阈值 | 金额 0 分差；交易数 0 差；客货比 ≤0.01pp；Top-N 集合 ≥99% |
| 回滚 | 开关置 off；旧 Redis `CACHE_TOLL_DAY_FLOW` 保留 ≥30 天 |
| 风险 | 收费额单位（万元/亿元）、冲正、跨日归属 |

### 3.2 综合大屏域

| 项 | 内容 |
|---|---|
| 范围 | `NewBigScreenController`（32）、`BigScreenController`（35）中的指标类端点 |
| 依赖 | `/portal/metrics/highway/overview`、`/traffic/flow`、`/traffic/incidents`、`/equipment/availability`；视频/救援/天气仍走专业适配器 |
| 开关 | `portal.adapter.bigscreen.mode` |
| 阈值 | 总流量 0 差；在线率 ≤0.01pp；事件数 0 差；页面首屏 P95 ≤2s |
| 回滚 | 开关 off；旧 Redis 读模型保留 |
| 风险 | N+1 调用、页面聚合口径、缓存年龄 |

### 3.3 路网监测与流量分析域

| 项 | 内容 |
|---|---|
| 范围 | `BrainFlowRankController`（15）、`CarFlowController`（2）、`CarFlowCacheController`（3）、`CrossCacheController`（7）、`SectionController`（2）、`RealTimeTrafficController`（1）、`PcRealTimeTrafficController`（2） |
| 依赖 | `/traffic/rank`、`/traffic/flow`；省界 `/boundary/summary` |
| 阈值 | 排名集合 ≥99%；流量 0 差；拥堵状态与旧口径一致 |
| 风险 | `rankType` 语义、跨省去重、实时 vs 5min |

### 3.4 服务区域

| 项 | 内容 |
|---|---|
| 范围 | `ServiceAreaController`（2）、`ServiceAreaPcController`（8）、`ServiceAreaPcBigScreenController`（1）、`ServiceAreaPcPopupController`（3）、`ServiceCloudController`（5） |
| 依赖 | `/service-area/summary`；真实进出事件（OPEN-011） |
| 阻断 | 若只有快照无历史事件，历史分析不承诺；`31.04/1.84/3.06` 硬编码指标 `BLOCKED_BUSINESS` |
| 风险 | 在场估计、停留时长、收入/能源来源 |

### 3.5 视频域

| 项 | 内容 |
|---|---|
| 范围 | `VideoController`（9）、`PcVideoController`（8）、`VideoCloudController`（2）、`PcVideoCloudController`（3）、`MonitorController`（7） |
| 决策 | 视频仍由海康/视频平台提供；湖仓只存摄像机维度、AI 事件、媒体 URI；**不迁移播放链路** |
| 处置 | `KEEP`（保留原实现），仅补统一鉴权与审计 |
| 风险 | 播放 URL 泄露、跨域 |

### 3.6 养护/机电/调度/资产

| 项 | 内容 |
|---|---|
| 范围 | `MaintainCloudController`（39）、`MaintainController`（3）、`TunnelController`（12）、`WeighController`（8）、`DispatchController`（23）、`DispatchNewController`（24）、`AssetCloudController`（7）、`InControlController`（7）、`NewEnergyController`（4）、`RoadBroadcastController`（8）、`AlarmController`（9） |
| 决策 | 非车辆事实域，**`OUT_OF_SCOPE`**：继续由原系统/专业平台提供；Portal 仅保留入口与统一鉴权 |
| 例外 | `WeighController` 的称重查询可接 Silver（若源覆盖），否则 `KEEP` |
| 风险 | 被误认为“迁移完成”；需在矩阵中写明“不迁”理由 |

---

## 4. Backend 去写化 Runbook

| 步 | 动作 | 命令/检查 | 退出 |
|---|---|---|---|
| 1 | 确认 `SnapshotFlowKafkaConsumerV2` 是否生产启用 | 查 `application.yml` + 部署环境 + Kafka consumer group lag | 结论写入矩阵 |
| 2 | 冻结新增写路径 | 代码评审门禁 + 分支保护 | 无新写路径 |
| 3 | 迁读：`/base/fitting/*`、`/base/trailtracks/*`、`/manager/cartrackinfo` | 灰度开关 `backend.local-fact-read=false` | Backend 无本地事实读 |
| 4 | 迁写：报表切 API 后停月分表/ES | 停 `@KafkaListener`、停月分区任务 | 报表 0 调用 |
| 5 | 退役：删 consumer、ES 索引、月分区任务 | 保留 30 天只读 | 30 天无写入 |
| 6 | 证明：单写入者 SQL | 见下 | 证明报告 |

**单写入者验证 SQL（示例）**：

```sql
-- 过去 24h 各事实表的写入来源（按应用账号）
SELECT usename, count(*) AS stmts
FROM pg_stat_statements
WHERE query ILIKE '%insert into ods_%' OR query ILIKE '%insert into zdata_trail_fitting%'
GROUP BY usename;
-- 期望：仅 flink_online / lake_archive 账号，无 backend 账号
```

**ES 索引写入验证**：

```bash
# 过去 24h 是否有 Backend 写入 snapshot-flow
GET snapshot-flow/_stats/indexing
# 对比 24h 前后 indexing.total，期望增量为 0（Backend 已停写）
```

---

## 5. M5 / M5-B 退出条件

### 5.1 M5（车辆域）

| 条件 | 证据 |
|---|---|
| `LEGACY_DB=0` | 车辆指标查询 0 次访问旧库（APM/SQL 审计） |
| 旧 Redis 读=0 | 白名单外 Key 访问为 0；白名单 Key 有 TTL/删除计划 |
| 旧外部统计=0 | TrafficFlow/BrainFlowRank 调用为 0（网关日志） |
| 消费者=0 | 旧接口调用方盘点为 0 |
| 无未解释差异 | 30 天双跑报告 |
| 业务签字 | 指标 Owner 签收 |

### 5.2 M5-B（Backend 本地业务域）

| 条件 | 证据 |
|---|---|
| `dws-worker` 独立部署 | 部署清单 + 网络策略 |
| `DwsEtlService` 已迁出 API | API 无 MySQL 连接 |
| `dws_*` 口径签字 | 业务 Owner |
| `X-Data-Source=BACKEND_LEGACY_DB` 标识 | 响应头/日志 |
| 不宣称 Gold 覆盖 | 文档/接口说明 |

---

## 6. 开关与回滚命令

| 场景 | 命令/动作 | 验证 |
|---|---|---|
| 关闭某域新读 | `portal.adapter.<domain>.mode=off` | 页面回旧读，错误率恢复 |
| 关闭某域指标 | `portal.metrics.<domain>.mode=off` | API 返回旧源/503 明确 |
| ES 回退 | `POST /api/v3/es/activate?engine=legacy`；别名指回旧索引 | 查询恢复，旧索引保留 ≥7 天 |
| 关闭 ES 同步 | `traffic.sync.enabled=false`、`traffic.reconcile.enabled=false` | lag 不再增长 |
| 停止导出 full | `export-approval=true` 或关闭 full 开关 | full 请求 403 |
| 调度降级 | `scheduler.mode=single`；停 follower | 仅 leader 执行 |
| 湖仓暂停 | 停 Archive/Silver/Gold 作业；在线不受影响 | 在线 SLO 不变 |
| 图片回退 | `image.region=backup` 或切旧桶 | 签名 URL 可用 |

**所有回滚必须记录**：时间、操作人、原因、影响范围、验证结果、后续动作。

---

## 7. 组织与责任

| 角色 | 职责 | 交付 |
|---|---|---|
| 架构组 | 契约、ADR、跨域决策 | 01–10、附录 |
| Portal 团队 | Adapter、页面改造、灰度 | 域 Runbook、灰度记录 |
| Backend 团队 | 去写化、审批、`dws-worker` | 所有权矩阵、M5-B |
| API 团队 | 身份、导出、ES 门禁、指标 API | OpenAPI、MVE |
| 数据/湖仓团队 | Bronze/Silver/Gold、StarRocks | DQ 报告、双跑 |
| 平台/运维 | Kafka/OBS/Catalog/StarRocks/监控 | BOM、Runbook、演练 |
| 安全/合规 | PII、保留、导出、密钥 | 签字、渗透报告 |
| 业务 Owner | 口径、缺口接受、灰度签收 | 指标签字、`pre_bronze_gap` 签字 |

---

## 8. 关键依赖与前置

| 依赖 | 影响 | 前置动作 | Owner |
|---|---|---|---|
| UUM 全量机构接口 | 新 API 不可用 | 联调 + 签字 | UUM |
| JWKS 托管 | 身份链 | 证书/密钥管理 | 安全 |
| Backend approval introspection | 导出 | 接口 + 密钥 | Backend |
| Kafka 分层存储 | Bronze 追平 | 版本确认/插件 | 平台 |
| OBS/Catalog/StarRocks 版本 | 湖仓 | POC | 平台 |
| GaussDB CDC | 外部表接入 | 能力探测 | DBA |
| 图片网关 | 图片入湖 | 部署 + 压测 | 平台 |
| 业务口径 | 指标上线 | 指标注册表签字 | 业务 |

---

## 9. 里程碑检查表（可直接用于周会）

- [ ] W2：452 矩阵 100%，凭据轮换完成
- [ ] W4：Registry/字段映射/Metric Registry 初版
- [ ] W6：OpenAPI + mock，Portal/Backend 契约测试通过
- [ ] W8：BFF JWT + API 验签，8 类越权测试
- [ ] W10：导出 approvalToken + introspection，MVE-3
- [ ] W12：调度 fencing，MVE-5
- [ ] W14：ES 五步门禁，MVE-6
- [ ] W16：Bronze 影子 + offset 对账，MVE-1/11
- [ ] W20：Silver 8 类 + DQ 报告
- [ ] W24：Gold + StarRocks + 双跑，MVE-4/10
- [ ] W26：单域 shadow ≥7 天
- [ ] W28：单域灰度 5%→100%，回滚演练
- [ ] W32：扩面 + 旧链路下线审批

---

## 10. 参考

- [03 迁移 Spec](./03-digital-brain-portal接口迁移Spec.md)
- [04 验收](./04-生产部署安全与验收Spec.md)
- [05 ADR](./05-ADR与待决事项.md)
- [08 决策记录](./08-对抗审核缺陷修复决策记录.md)
