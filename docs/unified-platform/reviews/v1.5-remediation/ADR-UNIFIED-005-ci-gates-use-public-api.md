# ADR-UNIFIED-005：CI 路由覆盖检查使用 OpenAPI，数据库测试镜像单独登记环境豁免

- 状态：Accepted（测试门禁与镜像豁免已更新，等待 CI 验证）
- 日期：2026-12-14
- 范围：查询 API 覆盖测试与 DDL harness 镜像治理

## 背景与证据

本轮 CI run `49323961417` 显示：

1. 湖仓测试收集已恢复，但 `test_query_api_coverage.py` 的路由枚举只遍历 `app.routes`。当前 FastAPI 版本把 include_router 路由延迟包装，导致内部对象不再暴露传统的 `path/methods`，测试误报全部 14 个已实现路由缺失。OpenAPI 生成测试本身成功。
2. 镜像固化门禁发现 DDL harness 为绕过 GitHub runner 拉取镜像站的 403 而改用 Docker Hub，但未登记两处明确的环境级例外。

## 决策

1. 路由覆盖检查改为读取 `app.openapi()["paths"]`，通过 FastAPI 的公开 API 比对路径与方法，不再依赖内部 `app.routes` 实现细节。
2. 生产/Compose 镜像继续遵守 `deploy/images.env` 的镜像站基线。
3. 仅 GitHub-hosted DDL harness 的 openGauss 7.0.0 与 PostgreSQL 18.7 镜像允许 Docker Hub 直连；版本号必须与统一基线一致，且例外原因写入 `image_pins.py`。
4. 环境镜像拉取失败不等价于 DDL 兼容性失败；必须分开报告基础设施可用性和数据库测试结果。

## 验证

- 路由覆盖门禁重新执行，验证所有 OpenAPI 路径和 HTTP 方法。
- 镜像固化脚本必须将上述两处标记为有原因的豁免，不能产生未登记漂移。
- 新 CI run 必须真正启动两种数据库容器并执行 DDL harness。

## 后续变更（2026-12-15 审核）

`e1de624b` 回滚镜像引用到镜像站基线后，`docker run` 不再出现 Docker Hub 镜像，
`image_pins.py` 中为本工作流登记的两条 `opengauss` / `postgres` 环境豁免已无匹配对象，已删除。
Docker Hub 仅作为 `docker pull` 失败时的同 tag 回退源保留在工作流中（见 ADR-UNIFIED-002 后续变更）。
