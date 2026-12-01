package com.ruoyi.base.flink.dictionary;

import com.ruoyi.base.flink.model.DictionarySnapshot;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.streaming.api.functions.source.RichSourceFunction;

/** 周期性从 Redis 拉取全量位置字典并广播。 */
@Slf4j
public class DictionaryBroadcastSource extends RichSourceFunction<DictionarySnapshot> {

    private static final long serialVersionUID = 1L;

    private final String redisUri;
    private final long pollIntervalMs;
    private volatile boolean running = true;
    private transient RedisDictionaryService service;

    public DictionaryBroadcastSource(String redisUri, long pollIntervalMs) {
        this.redisUri = redisUri;
        this.pollIntervalMs = pollIntervalMs;
    }

    @Override
    public void open(org.apache.flink.configuration.Configuration parameters) {
        service = new RedisDictionaryService(redisUri);
    }

    @Override
    public void run(SourceContext<DictionarySnapshot> ctx) {
        long lastVersion = -1L;
        while (running) {
            try {
                DictionarySnapshot snapshot = service.load();
                if (snapshot.getVersion() != lastVersion) {
                    lastVersion = snapshot.getVersion();
                    ctx.collect(snapshot);
                    log.info("[字典] 已加载 {} 个位置，version={}", snapshot.getEntries().size(), lastVersion);
                }
            } catch (Exception e) {
                log.warn("[字典] 加载失败，将重试: {}", e.getMessage());
            }
            try {
                Thread.sleep(pollIntervalMs);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return;
            }
        }
    }

    @Override
    public void cancel() {
        running = false;
    }

    @Override
    public void close() {
        if (service != null) {
            service.close();
        }
    }
}
