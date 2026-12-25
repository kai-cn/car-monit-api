# pro-business-api resources 非运行期文件迁出说明

> @description 记录 `pro-business-api/src/main/resources` 下 `docs/`、`es/`、`sql/` 三类的可移动性判定、迁出映射、引用修正清单与验证结果；目的是在不改 Java 代码的前提下缩减 jar 中的非运行期文件（约 341 KB，占原 resources 88.7%）。
> @author Tencent Hunyuan Hy
> @date 2026-12-25 10:29:24
> @usage 查找迁移后 SQL/性能文档的新位置、复核引用完整性或需要回滚时阅读；后续往 resources 放文件前先按 §1 判定是否属于运行期资源。
> @dependencies [pom.xml](../pom.xml)、[setup_script/setup.sh](../setup_script/setup.sh)、[scripts/v3/es-init.ps1](../scripts/v3/es-init.ps1)

## 1. 可移动性判定（依据代码引用，而非目录名）

根 [pom.xml](../pom.xml) 的 `<build><resources>` 对 `src/main/resources` 开启 `<filtering>true</filtering>`，该目录下所有文件都会被打进 jar；因此「运行期不通过 classpath 读取」的文件属于非必需体积。

| 原目录 | 文件数 / 体积 | 运行期 classpath 读取 | 判定 | 依据 |
|---|---|---|---|---|
| `docs/` | 1 / 6,970 B | 无 | **可移动** | `HIGH_PERFORMANCE_SYNC.md` 为纯优化说明文档，全仓无 `@Value`/`ClassPathResource`/`getResourceAsStream` 引用 |
| `sql/` | 25 / 334,121 B | 无 | **可移动** | 全部为 DDL/索引/迁移脚本与 Python 编排脚本，由 DBA/运维脚本按**文件系统路径**执行，Java 侧无 `classpath:sql/...` 加载 |
| `es/` | 8 / 24,176 B | **有** | **不可移动** | `EsIndexManageService.buildSettingsAndMapping()` 用 `ClassPathResource("es/index/*.json")` 加载 3 个 mapping；`TrafficEsIndexService.readClasspath()` 用 `ClassPathResource("es/v3/*.json")` 加载 4 个模板 + 1 个 ILM 策略；`scripts/v3/es-init.ps1` 亦依赖该目录 |

> NOTE: 判定为「不可移动」的 `es/` 若需迁出，必须同步修改两个 Java 服务的 classpath 路径常量与 `es-init.ps1`，并做实机 ES 建索引回归；本次为纯资源瘦身，不触碰运行期代码。

## 2. 迁出映射

| 原路径（相对仓库根） | 新路径 | 理由 |
|---|---|---|
| `pro-business-api/src/main/resources/docs/HIGH_PERFORMANCE_SYNC.md` | `docs/HIGH_PERFORMANCE_SYNC.md` | 与仓库根既有性能优化文档同目录；且 `.dockerignore` 已排除 `docs`，不再进入 Docker 构建上下文 |
| `pro-business-api/src/main/resources/sql/`（含 `v3/`、`opt2/` 全部 25 个文件） | `deploy/sql/legacy/` | 沿用仓库 `deploy/sql/` 部署脚本约定；与生成器独占的 `deploy/sql/unified-platform/` 平级，避免触发 `unified-platform-spec.yml` 的路径门禁与 CODEOWNERS 写域限制 |

移动全部使用 `git mv`，保留重命名历史。

体积变化（以 clean 构建后的 jar 内 `BOOT-INF/classes/` 为准）：

- 迁移前：resources 384,449 B（其中 docs + sql = 341,091 B）
- 迁移后：resources 43,358 B，仅保留 `application*.yml`、`logback-spring.xml`、`spy.properties` 与 `es/**` 8 个 JSON

## 3. 引用修正清单

全部旧路径 `pro-business-api/src/main/resources/sql` 已替换为 `deploy/sql/legacy`，共修正 13 个文件：

- 可执行脚本：`setup_script/setup.sh`（`SQL_DIR`）、`docs/flink/evidence/20261224-opt2-migration/design/run_design_verify.sh`（`SQLDIR`）
- 迁移脚本内文档：`deploy/sql/legacy/opt2/README.md`（另含 2 条相对链接由 `../../../../../../docs/flink/` 修正为 `../../../../docs/flink/`，层级由 6 级改为 4 级）
- 设计/交接文档：`setup_script/README.md`、`docs/decisions-v3.md`、`docs/flink/36-表结构迁移工作量评估与落地方案.md`、`docs/flink/37-雪花ID主键与opt2表结构迁移落地.md`、`docs/flink/39-opt2省略与疑似遗漏字段重设计.md`、`docs/flink/40-任务现状与交接-20261224.md`、`docs/flink/evidence/20261224-opt2-migration/README.md`、`docs/unified-platform/parallel-dev/20-第十七轮交接.md`
- 跨语言副本：`car-monit-api-cpp/deploy/README.md`、`car-monit-api-cpp/deploy/initdb/02-placeholder-tables.sql`
- 对照手册（单独修正）：`car-monit-api-python/docs/Java-to-Python-对照手册.md` §8.3 剔除已迁出的两项、更新资源计数并指向本文

`es/` 未移动，故 `scripts/v3/es-init.ps1`、`docs/flink/09-工作记忆.md`、`docs/flink/10-CDC与ES一致性-架构设计与开发Spec.md`、`docs/flink/33-流水表与轨迹表全链路优化v2-25M实测.md`、`docs/flink/evidence/20261216-es9-startup-e2e/README.md`、`docs/architecture-traffic-query-design.md` 等所有 `es/v3`、`es/index` 引用保持原样有效。

## 4. 验证

- `git grep -n "pro-business-api/src/main/resources/sql|pro-business-api/src/main/resources/docs"`：0 命中。
- `mvn -pl pro-business-api -am clean package -DskipTests`（JDK 21）：`BUILD SUCCESS`。
- 检查 `pro-business-api/target/pro-business-api-1.0.jar.original`：jar 内 `es/` 8 个 JSON 完整，`docs/`、`sql/` 均已消失。
- `deploy/sql/legacy/opt2/README.md` 两条相对链接按新层级 4 级上溯可解析到 `docs/flink/36-*`、`37-*`。

## 5. 回滚

```bash
git mv deploy/sql/legacy pro-business-api/src/main/resources/sql
git mv docs/HIGH_PERFORMANCE_SYNC.md pro-business-api/src/main/resources/docs/HIGH_PERFORMANCE_SYNC.md
git revert <本次提交>
```

回滚后需重新执行 `mvn clean package`，清除 `target/classes` 中残留的旧目录。
