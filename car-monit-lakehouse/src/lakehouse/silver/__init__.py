"""Silver 层：8 类事实标准化、维度 SCD2、数据质量规则、血缘。

归属：A-湖仓 / T-09。详见 ``docs/unified-platform/write-domains.md``。

边界（违反任一条，对账就不可能通过）：

1. **只在 Bronze 之上加工**，不回读 ``ods_raw_event_archive``——它丢 UPDATE/DELETE、
   无版本、明文车牌、无分区，不是事实源（ADR-006）。
2. **按 ``sourceVersion`` 收敛**：同一 ``sourceKey`` 的多次投递，只保留版本序最高的；
   版本质量未知时按 ``SOURCE_VERSION_UNKNOWN`` 处理，不猜顺序。
3. **DELETE 生成 tombstone**，不物理删除。下游 Gold 重算受影响分区。
4. **``plateRaw`` 不落湖仓**：只留 ``plateToken``（HMAC-SHA-256，带 keyVersion）。
5. **``cid`` 仅作在线兼容键**：它依赖首点到达顺序，不可作为可重建主键；
   湖仓主键用 ``trajectoryId``（ADR-017）。

验收：对账差异 < 0.01%；迟到/乱序/跨日/跨年样本全过。
"""
