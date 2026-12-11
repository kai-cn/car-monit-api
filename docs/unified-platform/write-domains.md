# 并行开发写域表（T-00 产物）

> **这份文件是 8 个 agent 同时开工的前提。**
> 开工前先在这里找到自己的任务 ID，确认写域；写域外的文件一律不改。
> 与 [`.github/CODEOWNERS`](../../.github/CODEOWNERS) 配套：这里是逻辑规则，那里是 GitHub 强制。

---

## 1. 五条硬规则

1. **写域独占**——只改自己名下的路径。发现别处有问题，写进 `reviews/` 的待办，不要改。
2. **契约单向**——`contracts/unified-platform/` 只读。改契约唯一通道：
   改 `appendix/D-来源注册表.json` → `gen_contracts.py` → 提交。同一时刻只允许一个 agent 持有契约写锁。
3. **门禁可自证**——完成的标准是验收命令能跑绿，且**故意改坏时会红**。只测通过等于没测。
4. **Mock 先行**——有上游依赖的任务先用 fixture 固定接口，不等上游。
5. **不做顺手重构**——边界外一行都不改。

---

## 2. 写域分配

### 2.1 契约线（A-契约）

| 任务 | 独占写域 | 禁止改动 | 验收 |
|---|---|---|---|
| **T-01** Java 契约运行时 | `unified-contract/**` | `tools/unified-platform/jcs.py`、`contracts/**` | 与 `jcs.py` 对拍 20 RFC 向量 + 1 万随机双精度零差异 |
| **T-12** 三方一致性门禁 | `tools/unified-platform/tests/test_*parity*.py`、`unified-contract/src/test/**` | 任何 `main/` 下的实现代码 | Java/Python/Flink 三方判定与错误码逐例一致 |

> **`unified-contract` 的依赖纪律**：零三方依赖、Java 8 字节码。它不是 Flink reactor 的成员，
> 跨 reactor 引用方式见 ADR-062。**不要**在这个模块里引入 Spring/Jackson/Flink。

### 2.2 在线服务化线（A-身份 / A-调度 / A-API）

| 任务 | 独占写域 | 禁止改动 | 验收 |
|---|---|---|---|
| **T-02** 身份桥 | `pro-business-api/.../base/auth/**`、`config/SecurityConfig*.java` | `InternalEndpointGuardConfig`（内部端点还在用）、`.../portal/**` | MVE-7 八类越权 |
| **T-03** 导出审批 | `.../v3/export/**`、`.../export/approval/**` | `ExportV3Controller` 的既有入参契约 | MVE-3 五项 |
| **T-04** 调度选主 | `.../base/scheduler/**` | 27 个 `@Scheduled` 所在业务类的**业务逻辑**（只加 leader 判断，不改逻辑） | MVE-5：kill -9 ≤60s 接管、旧 leader 0 写 |
| **T-07** Portal Metrics | `.../base/portal/**` | `/api/v1/bigscreen/stats/*` 的 body（一个字节都不能变） | 与 `appendix/F` OpenAPI 逐端点一致 |
| **T-08** ES 门禁接入 | `.../service/v3/es/cutover/**` | `service/v3/es/` 下既有 5 个类、`TrafficQueryEngineService` | MVE-6：报告不合格拒绝且不改别名 |
| **T-11** Backend 去写化 | `.../dws/**`、`car-monit-backend` 仓 | `pro-business-api` 其他包 | M5-B 五项 |

> **T-04 与 T-03/T-11 的交叉点**：`ExportTaskService`、`DwsEtlService` 都带 `@Scheduled`。
> T-04 只提供**机制**（`@LeaderOnly` 注解 + 切面），**不直接改这些类**；
> 打标由各自 owner 在自己任务里做。这样两条线不撞。
>
> **T-08 不是从零开始**：`POST /api/v3/es/activate` 已存在，但做的是**查询引擎切换**
> （读哪条链路），**不是**索引别名切换。两者语义不同，不要复用同一端点。

### 2.3 湖仓线（A-流 / A-湖仓）

| 任务 | 独占写域 | 禁止改动 | 验收 |
|---|---|---|---|
| **T-05** Flink Bronze 归档 | `car-monit-flink/flink-trail-archive/**`、`car-monit-flink/pom.xml` | `car-monit-lakehouse/**`（它是对拍基准） | MVE-1 行数规则 + 与基座同表对拍 |
| **T-09** Silver | `car-monit-lakehouse/src/lakehouse/silver/**` | `pipeline.py`、`writer.py`（Bronze 主链路） | 对账差异 <0.01% |
| **T-10** 媒体 | `car-monit-lakehouse/src/lakehouse/media/**`、`pro-business-api/.../base/media/**` | 图片二进制入 Iceberg/DB | MVE-9 |
| **T-13** Gold | `car-monit-lakehouse/src/lakehouse/gold/**` | `appendix/C-指标注册表.csv`（口径来源，只读） | 重算幂等 + 双跑达阈值 |
| **T-15** 对账 | `car-monit-lakehouse/src/lakehouse/reconcile/**` | `tools/unified-platform/reconcile_bronze.py`（标准） | 未知差异 = 失败 |
| **T-17** Trino 冷查询 | `car-monit-lakehouse/src/lakehouse/trino/**`、`.../large/**` | 在线大屏路径 | 不回退 `openGauss LIKE` |

### 2.4 数据与治理线（A-数据 / A-验收）

| 任务 | 独占写域 | 禁止改动 | 验收 |
|---|---|---|---|
| **T-14** 指标双跑 | `tools/unified-platform/tests/fixtures/metrics/**` | `metric_diff.py` 判定逻辑 | 改坏 fixture 必须报差异 |
| **T-18** 452 矩阵复核 | `appendix/A-Portal接口迁移矩阵.csv`（仅 owner/reason 列） | 其他列、其他附录 | 空值 0 + 112 个 KEEP 有 owner |
| **T-23** 文档收敛 | `docs/unified-platform/**` | `reviews/`（证据不可篡改） | `spec_lint` PASS |
| **T-06** Secret Scan | `.github/workflows/secret-scan.yml`、`docs/security/**` | 业务代码 | 假 token 进测试分支 → CI 必红 |
| **T-19–T-24** 验收 | `tests/perf/**`、`docs/reviews/**` | 业务代码 | 各项达标报告 |

---

## 3. 共享文件的串行点

以下文件**天然冲突**，只能由指定角色改，其他任务一律走 PR 描述申请：

| 文件 | 为什么是串行点 | 唯一可改者 |
|---|---|---|
| 根 `pom.xml` | 6 个任务都要注册模块 | **T-00 已改完，之后冻结** |
| `car-monit-flink/pom.xml` | 同上 | **T-00 已改完，之后冻结** |
| `tools/unified-platform/gen_migrations.py` 的 `SECTION_MAP` | 迁移全局有序，不能并行 | A-数据 |
| `docs/unified-platform/appendix/D-来源注册表.json` | 契约单向生成的唯一入口 | A-契约 |
| `docs/unified-platform/README.md` | 全员引用 | A-数据（T-23） |
| `.github/workflows/unified-platform-spec.yml` | 门禁总入口 | A-数据 |

---

## 4. 想改别人的域怎么办

1. **不改**。先在自己的 PR 描述里写清「需要 X 域改什么、为什么、影响面」。
2. 由该域 owner 在自己的分支里改，或由协调者指定一次性的跨域 PR。
3. 跨域 PR 必须同时更新本文件的写域表，否则下一次并行还会撞。

---

## 5. 已冻结的路径

T-00 之后，下列路径视为冻结，任何改动需要 ADR：

| 路径 | 冻结理由 |
|---|---|
| `/pom.xml`、`/car-monit-flink/pom.xml` 的 `<modules>` | 模块划分已定，再加模块要重新评估构建顺序 |
| `deploy/sql/unified-platform/{ctl,lake}/V1__*.sql` | 已进环境，改内容等于改历史（见 `NUMBERING.md`） |
| `docs/unified-platform/spec-legacy/**` | 2026-12-10 谱系，只读留存 |
| `docs/unified-platform/reviews/**` | 审查证据，只增不改 |
| `unified-contract` 的零依赖 + Java 8 | 跨 Spring Boot 与 Flink 两个运行时复用的前提 |

---

## 6. 变更记录

| 日期 | 变更 | 作者 |
|---|---|---|
| 2026-12-11 | 首版：T-00 建立写域表，配套 CODEOWNERS 与 6 个骨架 | T-00 |
| 2026-12-11 | 更正：`ctl.leader_epoch` 已存在于基线，T-04 不需新建迁移；T-08 与既有 ES 服务分包 | T-00 |
