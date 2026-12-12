package com.ruoyi.base.service.v3.es.cutover;

import org.elasticsearch.client.RestHighLevelClient;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import java.time.Duration;

/**
 * ES 切换门禁装配。
 *
 * <p>不设 {@code enabled} 开关：这是一条只在运维显式调用时才走到的路径，
 * 关掉它没有收益，却会让"忘了开"变成一个没有报警的缺口。
 */
@Configuration
public class CutoverConfig {

    @Bean
    public ActivationGate activationGate(@Value("${traffic.es.report-max-age:30m}") Duration maxReportAge) {
        return new ActivationGate(maxReportAge);
    }

    @Bean
    public AliasInspector aliasInspector(RestHighLevelClient esClient) {
        return new EsAliasInspector(esClient);
    }

    @Bean
    public CutoverAudit cutoverAudit() {
        return new LoggingCutoverAudit();
    }

    @Bean
    public CutoverService cutoverService(ActivationGate gate, RestHighLevelClient esClient,
                                        AliasInspector inspector, CutoverAudit audit) {
        return new CutoverService(gate, new EsAliasSwapper(esClient), inspector, audit);
    }
}
