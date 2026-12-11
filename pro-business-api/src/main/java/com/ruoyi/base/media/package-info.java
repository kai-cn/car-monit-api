/**
 * 媒体对象：内容寻址、缩略图、签名 URL、生命周期。
 *
 * <p><b>归属</b>：A-湖仓 / T-10。详见 {@code docs/unified-platform/write-domains.md}。
 *
 * <p><b>键</b>：{@code imageId = "img_" + base32(sha256)[0:26]}——<b>128 位，不是 xxhash64</b>。
 * 64 位在 261 亿对象/年下期望碰撞 3 次/年，证据图片会串号（ADR-046）。
 *
 * <p><b>边界</b>：
 * <ul>
 *   <li>二进制<b>不进</b> Kafka / Iceberg / DB；Kafka 只传 {@code imageId + 元数据 + sha256}</li>
 *   <li>对外只发签名 URL（TTL 300/600/3600s），不暴露桶</li>
 *   <li>删除必须留审计（{@code ctl.image_deletion_audit}）</li>
 * </ul>
 *
 * @author A-湖仓
 * @since T-00（骨架）；T-10 实现
 */
package com.ruoyi.base.media;
