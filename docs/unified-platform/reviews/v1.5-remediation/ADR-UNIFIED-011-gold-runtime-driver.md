# ADR-UNIFIED-011：生产镜像必须包含 Gold fencing 所需的 PostgreSQL 驱动

- 状态：Accepted（镜像依赖与运行文档已更新，等待 CI/镜像构建验证）
- 日期：2026-12-14
- 范围：`car-monit-lakehouse/Dockerfile`
- 影响级别：P1 生产启动正确性

## 背景

ADR-UNIFIED-010 的生产 Gold CLI 通过 `psycopg` 查询 `ctl.leader_epoch`。但原 Dockerfile 只安装 `.[kafka]`，没有安装项目的 `postgres` extra。即使配置了 `LAKEHOUSE_CONTROL_DSN`，生产镜像执行 Gold 仍会因缺少驱动而失败。

## 决策

1. 湖仓运行镜像安装 `.[kafka,postgres]`，确保 ingest 与 Gold 生产入口需要的驱动都在镜像内。
2. README 明确记录 `LAKEHOUSE_CONTROL_DSN` 的生产用途和 Secret 注入要求。
3. README 位点恢复说明同步更新：Bronze compaction 快照继承 checkpoint，不再写“维护快照不带位点”。

## 验证

依赖由 Docker build 安装；单元测试覆盖 PostgreSQL epoch source。完整镜像构建和真实控制库连接仍需在部署环境验证。
