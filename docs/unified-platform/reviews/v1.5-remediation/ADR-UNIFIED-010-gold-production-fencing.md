# ADR-UNIFIED-010：生产 Gold 物化必须读取有效 leader lease 执行 fencing

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：Silver → Gold 生产物化入口
- 影响级别：P1 并发写入与一致性

## 背景与根因

`GoldPipeline` 实现了可注入的 `epoch_source`，并在每个主题提交前校验 epoch；但生产 CLI `cmd_gold` 只传入 `--epoch`，没有传入 `epoch_source`。由于 `_guard_epoch` 将 `epoch_source=None` 视为离线单写者模式，生产入口实际上绕过了 fencing。

另一个边界是仅比较 epoch 不够：如果租约已过期但新 leader 尚未接管，数据库中的 epoch 可能仍是旧值。必须同时检查 `lease_until > now()`，失效/过期租约返回 None，触发 fail-closed。

## 决策

1. 生产 `lakehouse gold` 必须同时提供 `--epoch` 与 `LAKEHOUSE_CONTROL_DSN`。
2. 通过 PostgreSQL 协议读取 `ctl.leader_epoch` 中 `lock_name='metrics-materializer'` 且 `lease_until > now()` 的当前 epoch。
3. 缺失/过期租约返回 None；数据库不可用、驱动缺失或查询异常直接失败，不降级成无 fencing。
4. 仅开发/离线单进程模式允许 `epoch_source=None`，与既有离线重算测试语义保持一致。
5. 生产容器必须安装 `car-monit-lakehouse[postgres]`，并通过 Secret 管理 `LAKEHOUSE_CONTROL_DSN`。

## 验证

新增单元测试覆盖有效 lease 返回 epoch、缺失/过期 lease 返回 None，并断言 SQL 过滤 `lease_until > now()`。
