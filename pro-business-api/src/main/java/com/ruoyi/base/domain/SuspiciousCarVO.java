package com.ruoyi.base.domain;

import lombok.Data;


@Data
public class SuspiciousCarVO {

    /** 请求时间戳（毫秒）。 */
    private Long timeStamp;

    /** 每次同步调用唯一的 UUID，用于接收端防重放。 */
    private String requestId;

    /** 发送端序列化后的轨迹 JSON；签名覆盖该字段的完整文本。 */
    private String payload;

    /** HMAC-SHA256 十六进制签名。 */
    private String signature;


}
