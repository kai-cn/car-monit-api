# ADR-UNIFIED-002：数据库集成测试使用可信镜像源和运行时随机凭据

- 状态：Accepted（CI 工作流已更新，等待后续运行验证）
- 日期：2026-12-14
- 范围：`.github/workflows/unified-platform-spec.yml` 的 DDL harness

## 背景与证据

提交 `7ab6b7fc31ba51b2d5359c85e8eeee56565885e3` 触发的 workflow run `49323079404` 中，DDL harness 在拉取 openGauss 镜像时失败：镜像代理返回 HTTP 403，导致 openGauss 与 PostgreSQL DDL 实测步骤均被跳过。失败发生在容器启动阶段，不能据此判定 SQL/DDL 不兼容。

同一 workflow 原先在 YAML 中硬编码了 openGauss 管理员、测试用户和 PostgreSQL 测试密码。虽然这些口令用于短生命周期 CI 容器，但固定凭据仍会进入 Git 历史和 workflow 定义，不符合最小暴露原则。

## 决策

1. 将镜像引用改为明确的 Docker Hub 官方命名空间：`docker.io/apecloud/opengauss:7.0.0` 与 `docker.io/library/postgres:18.7`，避免依赖不稳定的第三方镜像代理。
2. 每次 workflow run 使用密码学安全随机数生成临时口令；通过 GitHub Actions 环境文件传递，并使用 `::add-mask::` 屏蔽日志。
3. 测试连接串只在运行步骤中引用环境变量，不把密码写入仓库文件。
4. 保留 openGauss 与 PostgreSQL 双引擎真实 DDL 实测；容器拉取失败应明确视为环境验证失败，不允许被标记为 SQL 通过。

## 验证边界

当前 run 的 openGauss DDL 测试未执行（镜像下载失败）。本次 workflow 修改必须由新的 Actions run 验证；在新 run 完成前，不能声称双引擎 DDL 实测通过。

## 后续变更（2026-12-15 审核）

1. `e1de624b` 回滚了决策 1：`docker run` 的镜像引用恢复为 `deploy/images.env` 的镜像站基线
   （`docker.1ms.run/...`），与全仓镜像固化口径一致。决策 2、3（运行时随机凭据、不写死密码）保留。
2. 镜像站该镜像层在 GitHub-hosted runner 上仍会返回 CloudFront 403（run `49328368565` 复现）。
   现改为「先 `docker pull` 基线镜像；失败则 `docker pull` Docker Hub 同 tag 镜像并 `docker tag`
   回基线名」，`docker run` 仍只引用基线镜像名，不改变镜像固化口径。
3. 原随机口令用 `secrets.token_hex(24)`，只有小写字母与数字两类字符，不满足 openGauss 默认
   `password_policy=1` 的「至少三类字符」要求，会在 `gs_initdb` / `CREATE USER` 阶段被拒绝。
   生成器改为同时包含大小写字母、数字与 URL 安全特殊字符（`-`、`_`）。
