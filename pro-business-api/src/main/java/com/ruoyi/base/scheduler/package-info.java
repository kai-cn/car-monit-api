/**
 * 调度选主：DB advisory lock + {@code leader_epoch} fencing。
 *
 * <p><b>归属</b>：A-调度 / T-04。详见 {@code docs/unified-platform/write-domains.md}。
 *
 * <p><b>为什么需要</b>：本工程实测有 <b>27 个无锁 {@code @Scheduled}</b>，
 * 多实例部署会重复物化、重复导出。不是理论风险，是已经存在的缺陷。
 *
 * <p><b>做法</b>：
 * <ul>
 *   <li>选主<b>只用 DB advisory lock</b>（{@code pg_try_advisory_lock}），不用 Redis / ZK / Quartz 集群</li>
 *   <li>{@code leader_epoch(lock_name, epoch, owner_id, lease_until, updated_at)}，30s 租约、10s 续租、≤60s 切换</li>
 *   <li>写操作带 {@code epoch}，写入端校验 {@code epoch>=current AND lease_until>now()}；旧 leader 只读</li>
 * </ul>
 *
 * <p>表已存在：{@code deploy/sql/unified-platform/ctl/V1__baseline.sql} 的 {@code ctl.leader_epoch}，
 * 由 {@code appendix/E-核心DDL.sql} §6 生成。<b>不要手写新的迁移文件</b>（见 ADR-063）。
 *
 * @author A-调度
 * @since T-00（骨架）；T-04 实现
 */
package com.ruoyi.base.scheduler;
