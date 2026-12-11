# Agent 任务卡（可直接投喂）

> 用法：把对应的一张卡整段贴给一个 agent。每张卡自带**上下文、边界、验收**，agent 不需要读别人的代码就能判断自己完成没有。
> 全局规则见文末 §G，**每张卡都要带上**。

---

## 卡 A-平台 · T-00b Boot 4.1.2 / JDK 21 移植

**你是谁**：把已经停更的 Spring Boot 2.7.18 / JDK 8 换掉，**在你之后开工的 12 个 Java 任务才不会白做**。

**上下文**
- 参考实现：分支 `car-monit-api-jdk17`（`b962832b`），已实机跑通；迁移笔记在 `docs/v3/springboot4-migration.md`，**先读它**，9 条踩坑能省你两天
- **不要 `git merge` 它**。它落后基线 518 个提交，会带回：k3s/native-image/parity 三条无关议程、硬编码生产 IP（`36.200.31.15` / `223.84.150.189`，基线已由 `25045d72` 清理）、红的 Master Gate
- 已验证的 JDK 21 快照在本地分支 `prototype/jdk21-port`（基于 `prototype/boot4-port` 再切 21）。**直接从这里取**，不要从 jdk17/jdk21 远程分支取
- 版本跃迁：Boot 2.7.18→**4.1.2**、Framework 5.3→**7.0**、Servlet `javax`→**`jakarta`**、Jackson 2→**3（`tools.jackson`）**、Kafka 2.8→**4.1**、**JDK 8→21**
- `prototype/jdk21-port` 已实测：`mvn clean package` BUILD SUCCESS（218 源文件 `release 21`，major=65）、25 tests OK（含 1 个上下文冒烟）；21 相对 17 只是 `java.version` 一行变更
- 迁移性质：**无 DDL/DML**，回滚只需换回旧制品

**要做什么**
1. 从 `prototype/jdk21-port` 取升级本体（84 个 java/pom/yml/Dockerfile + 已切 21 的 CI/Docker + 上下文冒烟测试），**剔除** `META-INF/native-image/**` 与 `docs/v3/k3s-*.md`
2. 修 5 个已知问题：
   - `application.yml` 保留基线的 `${ENV:127.0.0.1}` 注入，**拒绝**分支带回的公网 IP
   - `.github/workflows/readonly-parity-cloud.yml` 8 处 `--spring.redis.*` → `--spring.data.redis.*`（Boot 3 起改前缀，不改会**静默失效**）
   - 补 ADR：`VehicleTrackFlinkJob` 与 `car-monit-flink`（Flink 2.2.1）的归属
   - 重写 ADR-062：`unified-contract` 字节码随根 pom 升到 major=65（Java 21），Java 8 约束解除，**零依赖约束保留**
   - 更新 6 篇文档 13 处「Java 8 / Spring Boot 2.x」口径（`README`、`01-概要设计`、`02-详细设计`、`11-架构复核`、`15-工程决策记录`、`write-domains`）
3. 保留 `prototype/jdk21-port` 里的 `ContextSmokeTest`（实测 4.97s 通过）。配方：mock `DataSource` + 排除 6 个自动配置，**不要排除 KafkaAutoConfiguration**（否则缺 `kafkaListenerContainerFactory`）。全仓原本 0 个上下文测试，"能编译"证明不了"能启动"
4. 部署面：`docker/java.Dockerfile` 用 `temurin-21`；`.github/workflows/{_java,pr,master,release}.yml` 的 `jdk-version` 统一 **21**（基线写死 JDK8，不改 CI 必红）；systemd / k8s 的 `JAVA_OPTS` 加 `--add-opens=java.base/java.lang=ALL-UNNAMED`（Orika 反射，缺了**启动即挂**）
5. **删除 `VehicleTrackFlinkJob` 骨架**：它的 `TrailResultSink` 只 `log.info`、字典源返回空 Map，根本没有文档声称的"Redis+GaussDB 双写"；连同 `pro-business-api/pom.xml` 的 5 个 Flink 依赖一起清掉（删完后"双 Flink 版本"问题消失，不需要并存 ADR）。同步修正 `docs/flink/{00,02,06}` 的错误描述

**写域（只改这些）**
- 根 `pom.xml`、`pro-base-common/pom.xml`、`pro-business-api/pom.xml`
- `pro-base-common/src/**`、`pro-business-api/src/**`（仅 `javax→jakarta`、Jackson 3、配置前缀相关行）
- `pro-business-api/src/main/resources/application.yml`、`logback-spring.xml`
- `docker/java.Dockerfile`、`deploy/standalone/**`
- `docs/unified-platform/v1.0/15-工程决策记录.md`（ADR）、`unified-contract/README.md`

**绝对不要做**
- 不要 merge `car-monit-api-jdk17` 或 `car-monit-api-jdk21`，不要 `-X theirs` 一把梭
- 不要动 `pro-business-api/.../base/{auth,scheduler,portal,media}/**`（别人的域）
- 不要改 `car-monit-flink/` 的 Flink 2.2.1（独立 reactor，与本次无关）；删旧 Job ≠ 动新 reactor
- 不要把 ES 客户端升到 9.x（HLRC 已移除，属另一个任务）
- 不要为了"编译过"去删 `@SpringBootTest` 或降 `release`；也不要把 jdk21 分支夹带的 Forest 重启用、logback 硬编码 ERROR、247 个 `.class` 带进来

**验收（能失败才算数）**
```bash
mvn -B -ntp -DskipTests clean package                          # SUCCESS，4 模块
mvn -B -pl pro-business-api -am test -DskipTests=false         # 25 tests OK（24 原测 + 1 上下文冒烟）
mvn -B -f car-monit-flink/pom.xml -pl flink-trail-archive -am test  # 115 tests OK
python3 tools/unified-platform/spec_lint.py                    # PASS errors=0
python3 tools/unified-platform/tests/test_toolchain.py         # 61 tests OK
python3 tools/unified-platform/gen_migrations.py --check       # OK 6 files

# 必须 0 命中
grep -rn "36\.200\.31\.15\|223\.84\.150\.189\|172\.30\.100\.109" --include=*.yml --include=*.yaml .
grep -rn "spring\.redis\." .github scripts deploy docker
grep -rn "javax\.servlet\|javax\.validation\|javax\.annotation" --include=*.java .
grep -rn "VehicleTrackFlinkJob" --include=*.java pro-business-api/src   # 必须 0 命中

# 反证：把 @SpringBootTest 的 contextLoads 改坏一个 Bean → 必须红
```

**交付后立刻通知的人**：T-02 的 owner。他等这个开工。

---

## 卡 A-契约 · T-01 Java 契约运行时

**你是谁**：负责把 `payloadHash` 的规范化语义从 Python 移植到 Java，供 API 与 Flink 共用。

**上下文**
- 权威实现：`tools/unified-platform/jcs.py`（RFC 8785 规范化 + 键按 UTF-16 code unit 排序 + ECMAScript 数字格式）
- 已有验证强度：与官方 `rfc8785` 包做差分测试，19,988 个随机双精度 + 3,000 个随机嵌套结构零差异
- 契约产物：`contracts/unified-platform/json-schema/`（12 来源自包含 Schema，无外部 `$ref`）
- 校验规则：`tools/unified-platform/validate_events.py` 的 S/E/V/T/H/P 六组规则码

**要做什么**
1. 在 T-00 已建好的 `unified-contract` 骨架上实现（**Java 21 字节码 + 零运行时依赖**，见 ADR-062 的最新修订；T-00b 已把 API 升到 JDK 21，不再需要取最低公共分母）
2. 实现 RFC 8785 JCS：键排序用 UTF-16 code unit、数字按 `Number::toString`、拒绝 NaN/Infinity/孤立代理对
3. 实现 `eventId` / `sourceKey` 推导（多列主键按 `k1=v1|k2=v2` 字典序）
4. 实现 envelope + 12 来源 Schema 校验，错误码与 `validate_events.py` **逐码一致**

**写域（只改这些）**
- `unified-contract/**`（新目录）
- 根 `pom.xml` 的 `<modules>` 一行（T-00 已预留则不动）

**绝对不要做**
- 不要在 `pro-business-api` 或 `car-monit-flink` 里加任何代码（T-12 之后由各自 owner 接入）
- 不要改 `tools/unified-platform/jcs.py` 或任何契约产物

**验收（能失败才算数）**
```bash
mvn -pl unified-contract test
# 必须包含：
# 1) RFC 8785 附录 B 的 20 个向量全过
# 2) 与 jcs.py 对拍 10,000 组随机双精度 + 3,000 组嵌套结构，零差异
# 3) 16 个负向样本，每个断言具体规则码（E002/E003/E006/E007/V001/V002/T006/H002…）
# 4) 故意改坏一个数字格式 → 测试必须红
```

---

## 卡 A-身份 · T-02 身份桥 + T-03 导出审批

**你是谁**：把「只有 `X-Internal-Token` 的 API」改成「有用户身份、有组织权限、fail-closed」的 API。

**上下文**
- **前置**：T-00b（Boot 4.1.2 / JDK 21 移植）必须先合。否则你写的是 Spring Security 5.7 的 API（`WebSecurityConfigurerAdapter`/`authorizeRequests`/`and()` 链），移植后**全部要重写**——Boot 4 带的是 Security 7，这些 API 已移除
- 现状：`InternalEndpointGuardConfig` 只有内部令牌；**无 `spring-boot-starter-security`**；`/base/**` 无用户鉴权
- **坑**：`pro-base-common/.../interceptor/SecurityInterceptor.java` **整个文件被 `/*` 注释掉**，配套的 `@PermissionAnon`/`@ValidHeader` 注解从未被任何 Controller 使用。这是历史死骨架，**不要试图"修好它"**——按 ADR-009 用 Spring Security 的 `SecurityFilterChain` 重新实现，把死代码单独提交删除（并在 PR 说明里写清楚）
- 设计：`UUM opaque token → BFF 校验 → UUM 全量 org-scopes → 签 RS256 JWT（exp≤300s）→ API JWKS 验签 → org scope 求交`
- 铁律：**fail-closed**。UUM 不可用时即使缓存未过期也必须 503；`orgScopes=[]` → 403；`orgCodes` 越界 → 403
- 导出：Backend 是审批唯一入口，签 `approvalToken`（exp≤600s），API 验签 + 调 `POST /api/backend/v1/approvals/{approvalId}/verify`（mTLS）；introspection 不可用 → 503，**不得放行**
- 共享 `X-Internal-Token` 只能运维重跑已存在任务，**不能新建/下载用户导出**

**写域**
- `pro-business-api/src/main/java/com/ruoyi/base/auth/**`（新包）
- `pro-business-api/src/main/java/com/ruoyi/base/config/SecurityConfig*.java`
- `pro-business-api/src/main/java/com/ruoyi/base/v3/export/**`、`.../export/approval/**`
- `pro-business-api/src/test/java/com/ruoyi/base/auth/**`

**绝对不要做**
- 不要改 `InternalEndpointGuardConfig` 的既有语义（内部端点还要用）
- 不要动 `.../portal/**`（A-API 的域）
- 不要真的连 UUM（用 WireMock 起 mock server）

**验收**
```bash
mvn -pl pro-business-api test -Dtest='*AuthzTest,*ApprovalTest'
```
八类越权必须逐条有测试：无 token 401／过期 401／`orgScopes=[]` 403／越界 orgCode 403／UUM down 503（缓存未过期也一样）／共享 token 当用户 token 403／`/base/**` 受保护／`/portal/**` 受保护。
导出三条：共享 token 403／无 approval 403／有效 200；外加 introspection 503 不放行、`exp>600s` 拒绝。

---

## 卡 A-调度 · T-04 调度选主 + T-11 Backend 去写化

**你是谁**：消灭「27 个无锁 `@Scheduled` 在多实例上重复物化」的问题。

**上下文**
- 实测：`grep -rn "@Scheduled" pro-business-api | wc -l` → **27**，与设计描述一致
- 设计：拆 `car-monit-scheduler` / `metrics-materializer` / `dws-worker` 三个部署单元
- 选主**只用 DB advisory lock**（`pg_try_advisory_lock`），**不用 Redis 锁**
- `leader_epoch(lock_name, epoch, owner_id, lease_until, updated_at)`；30s 租约、10s 续租、≤60s 切换
- 写操作带 `epoch`，写入端校验 `epoch>=current AND lease_until>now()`；旧 leader 只读

**写域**
- `pro-business-api/src/main/java/com/ruoyi/base/scheduler/**`
- `deploy/sql/unified-platform/ctl/V2__leader_epoch.sql`（T-00 已占号）
- `pro-business-api/src/main/java/com/ruoyi/base/service/v3/bigscreen/DwsEtlService.java`（迁出）

**绝对不要做**
- 不要改 27 个任务的业务逻辑，只加「是否 leader」的判断
- 不要用 Redis / ZooKeeper / Quartz 集群做选主

**验收**
```bash
# MVE-5：2 副本跑 24h；kill -9 leader；观察接管时间
# 断言：接管 ≤60s、旧 leader 写入次数 = 0、无重复物化（同一窗口只有一份结果）
```
外加：27 个 `@Scheduled` 全部有归属单元，没有游离的。

---

## 卡 A-流 · T-05 Flink Bronze 归档

**你是谁**：把 Kafka 原始事件可靠地落到 Iceberg Bronze，**权威自 `bronze_start_at` 起**。

**上下文**
- 已有参考实现：`car-monit-lakehouse/`（Python + PyIceberg，156 用例全绿，本地 6,996 条/s）
- 但**生产要 5 万条/s**，Python 单进程扛不住 → 必须 Flink
- 两者写**同一张 Iceberg 表、同一套快照位点语义**，切换不改表不改下游
- 铁律：append-only、每次投递一行、`ingest_id` 物理键、`is_duplicate/duplicate_of`、`archive_source` 仅 `KAFKA/REPAIR`
- 位点**绑在 Iceberg 快照上**，不依赖 Kafka consumer group offset 作为真相源
- 禁止从 `ods_raw_event_archive` 回填（丢 UPDATE/DELETE、无版本、明文、无分区）

**写域**
- `car-monit-flink/flink-trail-archive/**`（新模块）
- `car-monit-flink/pom.xml` 一行 `<module>`

**绝对不要做**
- 不要改 `car-monit-lakehouse/` 的代码（它是对拍基准）
- 不要在 Flink 里自己实现 JCS（用 A-契约 的 `unified-contract`）
- 不要写 `plateRaw` 明文进湖仓（只留 `plateToken = HMAC-SHA256(KMS keyVersion, plateGroupKey)`）

**验收**
```bash
# 1) MVE-1 行数规则：同一批事件，Bronze 行数 = 投递次数（不是事件数），重复投递产生 is_duplicate 行
# 2) 与 Python 基座对拍：同一批 2 万条，两边 Bronze 表内容与快照 offset 属性一致
# 3) 2 万条/s 灌入，DLQ = 0
# 4) 注入 900KB 毒丸 → 只进 DLQ，不拖垮 checkpoint
```

---

## 卡 A-湖仓 · T-10 媒体 + T-15 对账 + T-13 Gold

**你是谁**：负责湖仓的「图片对象」「对账」「指标」三块。

**上下文**
- 图片：`imageId = img_ + base32(sha256)[0:26]`（**128 位，不是 xxhash64**——64 位在 261 亿对象/年下期望碰撞 3 次/年，证据图会串号）
- 二进制**不进** Kafka/Iceberg/DB；Kafka 只传 `imageId + 元数据 + sha256`
- 生命周期：Standard 7d → IA 30d → Archive 180d → Cold → 删除（按保留类）；对外只发签名 URL（TTL 300/600/3600s）
- 对账三路：Kafka↔Bronze（offset 全覆盖 + hash 1%）、Bronze↔Silver（主键集合/行数）、Silver↔Gold（重算）
- 差异必须归类；**未知差异 = 验收失败**；缺口分类 `UNEXPLAINED`（阻断）/`PENDING_GAP`（阻断）/`SIGNED_GAP`（不阻断）/`RETENTION_EXPIRED`（不阻断，单列）
- Gold：9 主题、35 指标，**单写入者**（leader + fencing），从 Gold/Iceberg 可重建，不作事实源

**写域**
- `car-monit-lakehouse/src/lakehouse/media/**`、`.../reconcile/**`、`.../gold/**`
- `deploy/sql/unified-platform/lake/V*.sql`（新版本号，T-00 已分段）

**绝对不要做**
- 不要用 `xxhash64` 做任何 ID（`ingest_id` 也一样，必须是 `topic:partition:offset` 字符串）
- 不要让 Trino 进在线大屏（Trino 每次扫对象存储 P95 秒级）
- 不要把失败伪装成空结果

**验收**
```bash
cd car-monit-lakehouse && ./scripts/verify_all.sh
# 媒体：40 天模拟分层正确、费用偏差 <15%、同内容同键幂等
# 对账：故意漏一批 offset → 必须报 UNEXPLAINED 并阻断
# Gold：同一窗口重算两次结果一致；kill leader 后 ≤60s 接管且旧 leader 0 写
```

---

## 卡 A-API · T-07 Portal Metrics + T-08 ES 门禁 + T-16 双读 Adapter

**你是谁**：把设计里的 18 个 Portal 端点变成真接口，并守住「旧 body 一个字节都不能变」。

**上下文**
- 契约：`docs/unified-platform/appendix/F-portal-metrics-openapi.yaml`、`appendix/C-指标注册表.csv`
- **旧 `/api/v1/bigscreen/stats/*` 的 body 完全冻结**，元数据只走 Header：`X-Data-Source / X-As-Of / X-Age-Ms / X-Degrade / X-Cache / X-Metric-Version`
- 新能力只进 `/api/v1/portal/*`；body 变更需 v2 + DTO 双版本 + ADR
- 降级阶梯 L0–L5：**任何降级不得返回无 `asOf` 的数字，不得把失败伪装成空结果**；前端必须能区分「无数据」和「数据不可用」
- ES 五步：bootstrap → backfill → readiness+reconcile → activate → rollback
- **别名切换是单次 `POST /_aliases`**（remove+add 同时生效），分两次会出现检索真空
- `activate` 必须带 readiness 报告：`ok=true`、`attested_by` 非空、`mapping_version` 非空、`REBUILD` 域 `stale_docs=0`

**写域**
- `pro-business-api/src/main/java/com/ruoyi/base/portal/**`
- `pro-business-api/src/main/java/com/ruoyi/base/v3/es/**`

**绝对不要做**
- 不要改 `ExportV3Controller` / `UnifiedQueryController` / `LargeScaleQueryController`（别的卡在改）
- 不要改 `es_cutover.py`（它是门禁，不是实现）
- 不要在 Portal 侧做权限过滤（权限在 API 侧求交）

**验收**
```bash
# 1) 与 appendix/F OpenAPI 逐端点对拍：路径、方法、参数、错误码
# 2) 旧 bigscreen body golden 对比：字节级一致
# 3) 每个降级场景断言响应含 asOf/source/degraded
# 4) ES：readiness 报告不合格 → 拒绝 activate 且别名未变；activate 请求体只有一次 _aliases 调用
```

---

## 卡 A-数据 · T-14 双跑 + T-18 矩阵复核 + T-23 文档收敛

**你是谁**：负责数据侧的验证与文档一致性，不写业务代码。

**上下文**
- 双跑：输入 CSV 固定列 `metricId,scope,windowStart,windowEnd,value`；集合类指标 `value` 用 `|` 分隔
- 阈值读 `appendix/C-指标注册表.csv` 的「阈值规则」列：`exact / abs:x / pp:x / rel:x / topn:x / blocked / none / sla:<节>`；**规则无法解析直接失败，不猜宽容值**
- 三条不妥协语义：① 缺失键按差异计，不按 0 补齐；② `blocked/none/sla` 不参与数值比对但单独记账；③ 未登记指标判 `UNKNOWN_METRIC`
- 452 矩阵现状：`KEEP 112 / OUT_OF_SCOPE 153 / MIGRATE 66 / ADAPT 121`，空值 0
- 已知文档问题：`reviews/v1.2-adversarial/变更台账.md` 实际 **65 条**（P0×17/P1×35/P2×13），但 `v1.0/00-README.md` 写 **68 条**；顶层 `01–10` spec 谱系与 `v1.0/` 文档集口径冲突（ES 90d vs 7d 等）

**写域**
- `tools/unified-platform/tests/fixtures/metrics/**`
- `docs/unified-platform/appendix/A-Portal接口迁移矩阵.csv`（只改处置码/owner/理由列）
- `docs/unified-platform/`（T-23 阶段）

**绝对不要做**
- 不要改 `metric_diff.py` 的判定逻辑（它是标准）
- 不要为了让 lint 过而改数字——要改的是文档，不是校验器

**验收**
```bash
python3 tools/unified-platform/metric_diff.py --selftest
python3 tools/unified-platform/spec_lint.py     # 必须仍是 PASS, errors=0
# 负向：故意改坏一个 fixture → metric_diff 必须报差异
```

---

## 卡 A-验收 · T-06 安全 + T-19 压测 + T-20 灾备 + T-21 灰度 + T-24 Go-Live

**你是谁**：负责「能不能上线」的证明，产出报告而不是功能。

**上下文**
- 凭据现状：已参数化（`09-public-repo-hardening.md`），但**轮换未做**、Secret Scan 未进 CI
- 压测矩阵：T1–T12，含 5,000/s 突发、1 亿/日 × 30 天连续
- SLO：在线 RTO 5min / RPO 0；湖仓 RTO 2h / RPO 15min（机房级 RTO 4h 已降级为待签，ADR-053）
- 灰度：每域一张 Runbook，含 `switches / gray.steps[5%,25%,50%,100%] / dwell 3d / observe 指标 / rollback 触发与命令 / exit 条件`
- Go-Live：README §6 的 11 个 checkbox

**写域**
- `.github/workflows/secret-scan.yml`
- `tests/perf/**`、`docs/reviews/**`

**绝对不要做**
- 不要改业务代码；发现问题写进报告
- 不要在 workflow 里回显任何 secret（GitHub Actions 会回显）

**验收**
```bash
# Secret Scan：往测试分支提交一个假 token → CI 必须红
# 压测：T1–T12 逐项出报告，不达标要出扩容触发线与降级方案，不能只写"待优化"
# 灾备：真实演练，记录切换耗时与数据丢失量
```

---

## §G 全局规则（每张卡都带）

1. **写域独占**：只改你卡里列出的路径。发现别处有问题，写进 `docs/unified-platform/reviews/` 的待办，不要改。
2. **契约单向**：`contracts/unified-platform/` 只读。要改契约走唯一通道「改 `appendix/D-来源注册表.json` → `gen_contracts.py` → 提交」，且同一时刻只允许一个 agent 改。
3. **门禁可自证**：完成的标准是「验收命令能跑绿」，不是「代码写完了」。只测通过的门禁等于没有门禁——**你的测试必须能在故意改坏时变红**。
4. **不做顺手重构**：任务边界外的文件一律不改。
5. **数字不手写**：容量、成本、保留期一律来自 `model/platform-model.yaml`，由 `model_check.py` 渲染；文档里的数字是渲染结果。
6. **DDL 结论必须带引擎版本**：`ddl_harness.py` 会打印引擎与版本，低于 `openGauss 7` / `PostgreSQL 18` 直接退出码 2。拿 PG 结论当 openGauss 结论，正是 v1.3 那 21 条缺陷的成因。
7. **失败不得伪装成空结果**：任何降级必须带 `asOf/source/degraded`。
8. **提交前跑**：`python3 tools/unified-platform/spec_lint.py` + `python3 tools/unified-platform/tests/test_toolchain.py`，必须仍全绿。
