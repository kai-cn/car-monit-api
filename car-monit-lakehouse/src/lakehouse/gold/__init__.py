"""Gold 层：9 个指标主题、35 个指标、StarRocks 物化。

归属：A-湖仓 / T-13。详见 ``docs/unified-platform/write-domains.md``。

边界：

1. **单写入者**：由 leader + ``epoch`` fencing 保证同一时刻只有一个物化进程，
   与 ``com.ruoyi.base.scheduler`` 共用 ``ctl.leader_epoch``。
2. **可重建**：Gold 从 Silver/Iceberg 可重算，重算必须幂等；
   Gold 不是事实源，丢了可以重算，不能反过来当真相。
3. **指标口径以 ``docs/unified-platform/appendix/C-指标注册表.csv`` 为准**，
   不在代码里另定阈值。双跑阈值也从那里读（``metric_diff.py``）。
4. **逃费/稽核/收入/预警不在这里**：那是 Backend 本地业务域（M5-B，ADR-014），
   标 ``X-Data-Source=BACKEND_LEGACY_DB``，不得宣称 Gold 已覆盖。
5. **数字不手写**：容量与成本来自 ``docs/unified-platform/model/platform-model.yaml``。

验收：同一窗口重算两次结果一致；双跑差异达注册表阈值（金额 0 分差、Top-N ≥99%）。
"""
