package com.ruoyi.base.service.v3.sync;

import com.ruoyi.base.service.v3.config.TrafficV3Properties;
import com.ruoyi.base.service.v3.es.CarWarningDocumentBuilder;
import com.ruoyi.base.service.v3.es.TrafficEsIndexService;
import com.ruoyi.mq.config.EsClient;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;

import java.util.Map;

/**
 * car-warning Outbox 消费者写入器：按 _id=id 幂等写/删 car-warning。
 */
@Slf4j
@Service
public class CarWarningIndexWriter {

    private final EsClient esClient;
    private final CarWarningDocumentBuilder documentBuilder;
    private final TrafficV3Properties properties;

    public CarWarningIndexWriter(EsClient esClient,
                                 CarWarningDocumentBuilder documentBuilder,
                                 TrafficV3Properties properties) {
        this.esClient = esClient;
        this.documentBuilder = documentBuilder;
        this.properties = properties;
    }

    public boolean indexOne(SearchSyncEvent event) {
        String id = event.getPk();
        if (id == null || id.isEmpty()) {
            log.warn("[V3预警同步] 事件缺少主键，丢弃: {}", event.getEventId());
            return false;
        }
        Exception last = null;
        for (int attempt = 1; attempt <= Math.max(3, properties.getSync().getMaxRetry()); attempt++) {
            try {
                if ("D".equalsIgnoreCase(event.getOp())) {
                    esClient.client().delete(d -> d
                            .index(TrafficEsIndexService.CAR_WARNING_INDEX).id(id));
                } else {
                    Map<String, Object> doc = event.getPayload();
                    if (doc == null || doc.isEmpty()) {
                        log.warn("[V3预警同步] payload 为空，跳过: id={}", id);
                        return false;
                    }
                    Map<String, Object> built = documentBuilder.build(doc);
                    esClient.client().index(i -> i
                            .index(TrafficEsIndexService.CAR_WARNING_INDEX).id(id).document(built));
                }
                return true;
            } catch (Exception e) {
                last = e;
                try {
                    Thread.sleep(200L * attempt);
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
        }
        log.error("[V3预警同步] 写入失败 id={}: {}", id, last == null ? "unknown" : last.getMessage());
        return false;
    }
}
