"""媒体对象：内容寻址、缩略图、生命周期、删除审计。

归属：A-湖仓 / T-10。详见 ``docs/unified-platform/write-domains.md``。

边界：

1. **``imageId = "img_" + base32(sha256)[0:26]``**——128 位，不是 xxhash64。
   64 位在 261 亿对象/年下期望碰撞 3 次/年，证据图片会串号（ADR-046）。
2. **二进制不进 Kafka/Iceberg/DB**：Kafka 只传 ``imageId + 元数据 + sha256``。
3. **同内容同键**：内容寻址天然幂等，重复上传不产生新对象。
4. **对外只发签名 URL**（TTL 300/600/3600s），不暴露桶、不给永久链接。
5. **删除必须留审计**（``ctl.image_deletion_audit``）；法务保全走 WORM。

验收：MVE-9（40 天模拟分层正确、费用偏差 <15%）。
"""
