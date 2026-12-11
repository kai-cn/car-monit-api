/**
 * Bronze 归档作业（Kafka → 契约校验 → PII → Iceberg）。
 *
 * <p><b>这个包负责什么</b>：把 Kafka 里的原始事件可靠地落到 Iceberg Bronze，
 * 使 Bronze 自 {@code bronze_start_at} 起成为原始事件的唯一历史权威。
 *
 * <p><b>四条不可协商的语义</b>（违反任何一条，对账就不可能通过）：
 *
 * <ol>
 *   <li><b>append-only，每次投递一行</b>：同一事件投递两次就是两行，用
 *       {@code is_duplicate}/{@code duplicate_of} 标记，不做 upsert。</li>
 *   <li><b>{@code ingest_id} 是物理键</b>，取值 {@code topic:partition:offset} 字符串。
 *       不要改回 64 位哈希——90 亿行/年下期望碰撞 2.2 次，用于去重会静默丢数（ADR-054）。</li>
 *   <li><b>位点绑在 Iceberg 快照上</b>，不依赖 Kafka consumer group offset 作为真相源。
 *       快照属性里带 offset，重放时以快照为准。</li>
 *   <li><b>禁止从 {@code ods_raw_event_archive} 回填</b>。它丢 UPDATE/DELETE、无版本、
 *       明文车牌、无分区，只能作为在线排查副本（ADR-006）。</li>
 * </ol>
 *
 * <p><b>PII</b>：{@code plateRaw} 不落湖仓。{@code plateToken} 用
 * {@code HMAC-SHA-256(KMS keyVersion, plateGroupKey)} 派生；payload 默认 AES-GCM 加密并带 key version。
 *
 * <p><b>对拍基准</b>：{@code car-monit-lakehouse}（Python/PyIceberg）已实现同一语义并有 156 个用例。
 * 本作业完成后必须与之跑同表同位点对拍，而不是只跑自己的单测。
 *
 * @author A-流
 * @since T-00（骨架）；T-05 实现
 */
package com.ruoyi.flink.archive;
