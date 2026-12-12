package com.ruoyi.base.auth;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/**
 * UUM 探针。
 *
 * <p>看起来多余——调用失败时 {@link HttpUumClient} 自己会把熔断标志置上。但那要求
 * "先有一次失败调用"，而缓存命中时根本不会发请求：UUM 半夜挂了，缓存每 60s 过期一次、
 * 过期后第一次请求才会发现，那一次请求已经被当成 503 处理了，可它之前的 60s 里
 * 已吊销的账号照样能查数据。
 *
 * <p>所以必须有一个<b>与业务请求无关</b>的探活：探针一失败，立刻全量转 503。
 *
 * <p>不加 {@code @LeaderOnly}：和心跳一样，每个实例都得知道上游死没死，
 * 只有 leader 探活等于让 follower 永远活在自己的缓存里。
 */
@Component
public class UumHealthProbe {

    private static final Logger log = LoggerFactory.getLogger(UumHealthProbe.class);

    private final HttpUumClient client;

    public UumHealthProbe(HttpUumClient client) {
        this.client = client;
    }

    @Scheduled(fixedDelayString = "${traffic.auth.uum-probe-interval:10s}",
            initialDelayString = "${traffic.auth.uum-probe-interval:10s}")
    public void probe() {
        if (!client.isUpstreamDown()) {
            // 正常时静默：每 10s 一行日志会把有用的告警刷没
            client.probe();
            return;
        }
        if (client.probe()) {
            log.info("[鉴权] UUM 探活恢复，鉴权放行恢复正常");
        }
    }
}
