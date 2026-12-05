/*
 * @description ES Bulk Sink：把 ChangeEvent 写成带外部版本的 index/delete 请求。
 *              关键语义（docs/flink/10 §5.2/§7.3/§7.4）：
 *              1) 每条请求带 version=sourceSeq + external_gte，重复/乱序自动收敛；
 *              2) 删除按「该表所有月索引」逐个删（USING INDEX 下拿不到旧月份），404 视为成功；
 *              3) bulk 响应逐条检查 items[]：409/删除 404 成功，429/5xx 单条重试 5 次，400/403 进 DLQ；
 *              4) checkpoint 前 flush，超时抛异常让 checkpoint 失败，绝不无限等待。
 *              不承诺 exactly-once：承诺「不丢 + 最终一致」（重放由版本吸收）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.metrics.Gauge;
import org.apache.flink.metrics.MetricGroup;
import org.apache.flink.runtime.state.FunctionInitializationContext;
import org.apache.flink.runtime.state.FunctionSnapshotContext;
import org.apache.flink.streaming.api.checkpoint.CheckpointedFunction;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * 幂等 bulk sink。
 */
public final class EsBulkSink extends RichSinkFunction<ChangeEvent> implements CheckpointedFunction {

    private static final Logger LOG = LoggerFactory.getLogger(EsBulkSink.class);

    /** checkpoint flush 预算：超过即让 checkpoint 失败，由上一轮 checkpoint 重放。 */
    private static final long FLUSH_TIMEOUT_MS = 30000L;
    /** 单个 bulk 请求上限（§7.1：500 条 / 5MB / 1s，任一先到即发）。 */
    private static final int MAX_BULK_BYTES = 5 * 1024 * 1024;
    /** 删除索引列表刷新间隔：月索引每月新增，缓存不能永久有效。 */
    private static final long INDEX_CACHE_TTL_MS = 3600000L;
    private static final ZoneId BUSINESS_ZONE = ZoneId.of("Asia/Shanghai");

    private final String esUrl;
    private final String esUser;
    private final String esPassword;
    private final String bootstrap;
    private final String dlqTopic;
    private final int batchSize;
    private final long flushIntervalMs;

    private transient EsHttpClient client;
    private transient KafkaProducer<String, String> dlq;
    private transient List<ChangeEvent> buffer;
    private transient Map<String, CachedIndices> indexCache;
    private transient long lastFlushAt;
    /** §7.6 指标：consumed/indexed/deleted/dedup_drop/bulk_retry/dlq。 */
    private transient Counter consumed;
    private transient Counter indexed;
    private transient Counter deleted;
    private transient Counter dedupDrop;
    private transient Counter bulkRetry;
    private transient Counter dlqCount;
    /** 最近一条事件的 ingest 延迟（now - commitTime），受时钟漂移影响，只作趋势。 */
    private transient volatile long lagMs;
    private transient String consumerId;

    public EsBulkSink(String esUrl, String esUser, String esPassword, String bootstrap, String dlqTopic,
                      int batchSize, long flushIntervalMs) {
        this.esUrl = esUrl;
        this.esUser = esUser;
        this.esPassword = esPassword;
        this.bootstrap = bootstrap;
        this.dlqTopic = dlqTopic;
        this.batchSize = batchSize;
        this.flushIntervalMs = flushIntervalMs;
    }

    @Override
    public void open(Configuration parameters) {
        client = new EsHttpClient(esUrl, esUser, esPassword, 3000, 30000);
        buffer = new ArrayList<ChangeEvent>(batchSize + 1);
        indexCache = new HashMap<String, CachedIndices>();
        lastFlushAt = System.currentTimeMillis();
        consumerId = "search-sync-v2/" + getRuntimeContext().getIndexOfThisSubtask();
        MetricGroup metrics = getRuntimeContext().getMetricGroup();
        consumed = metrics.counter("consumed");
        indexed = metrics.counter("indexed");
        deleted = metrics.counter("deleted");
        dedupDrop = metrics.counter("dedup_drop");
        bulkRetry = metrics.counter("bulk_retry");
        dlqCount = metrics.counter("dlq");
        metrics.gauge("lag_ms", new Gauge<Long>() {
            @Override
            public Long getValue() {
                return lagMs;
            }
        });
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        dlq = new KafkaProducer<String, String>(props);
        warmUpIndexCache();
    }

    @Override
    public void invoke(ChangeEvent event, Context context) throws Exception {
        consumed.inc();
        updateLag(event);
        buffer.add(event);
        long now = System.currentTimeMillis();
        if (buffer.size() >= batchSize || now - lastFlushAt >= flushIntervalMs) {
            flush(now + FLUSH_TIMEOUT_MS);
            lastFlushAt = now;
        }
    }

    /**
     * 把 buffer 全部写出；deadline 到了就抛异常（checkpoint 失败 → 重放，不丢）。
     */
    private void flush(long deadline) throws Exception {
        while (!buffer.isEmpty()) {
            if (System.currentTimeMillis() > deadline) {
                throw new IllegalStateException("bulk flush 超过 " + FLUSH_TIMEOUT_MS
                        + "ms 仍未完成，剩余 " + buffer.size() + " 条；主动失败以触发重放");
            }
            int size = Math.min(batchSize, buffer.size());
            List<ChangeEvent> chunk = new ArrayList<ChangeEvent>(buffer.subList(0, size));
            buffer.subList(0, size).clear();
            writeBatch(chunk);
        }
    }

    private void writeBatch(List<ChangeEvent> chunk) throws Exception {
        StringBuilder ndjson = new StringBuilder(chunk.size() * 400);
        List<RequestRef> refs = new ArrayList<RequestRef>(chunk.size());

        for (ChangeEvent event : chunk) {
            TableSpec spec = SearchTables.byLogical(event.getTable());
            if (spec == null) {
                toDlq(event, "unknown_table", "table=" + event.getTable());
                continue;
            }
            if (event.getSourceSeq() <= 0) {
                // external_gte 需要非负版本；0 无法覆盖任何已有文档，宁可暴露也不静默写坏
                toDlq(event, "bad_source_seq", "sourceSeq=" + event.getSourceSeq());
                continue;
            }
            String docId = BulkRequestBuilder.docId(spec, event.getPrimaryKey());
            if (event.isDelete()) {
                // 旧月份不可知：对该表所有月索引各发一条同版本 delete，404 视为成功
                for (String index : indicesOf(spec)) {
                    ndjson.append(BulkRequestBuilder.deleteAction(index, docId, event.getSourceSeq()));
                    refs.add(new RequestRef("delete", index, docId, event));
                }
                continue;
            }
            Map<String, Object> doc = event.getPayload();
            if (doc == null || doc.isEmpty()) {
                toDlq(event, "missing_payload", "payload is empty");
                continue;
            }
            String index = SearchDocumentMapper.indexName(spec, event.getEventTimeMillis());
            ndjson.append(BulkRequestBuilder.indexAction(index, docId, event.getSourceSeq()));
            ndjson.append(Json.write(doc)).append('\n');
            refs.add(new RequestRef("index", index, docId, event));

            if (ndjson.length() >= MAX_BULK_BYTES) {
                send(ndjson, refs);
                ndjson.setLength(0);
                refs = new ArrayList<RequestRef>(chunk.size());
            }
        }
        if (ndjson.length() > 0) {
            send(ndjson, refs);
        }
    }

    /**
     * 发一个 bulk 并逐条判定。ES 按请求顺序返回 items[]，故按下标配对；
     * 条数不一致说明响应被截断，直接失败（不能猜）。
     */
    private void send(StringBuilder ndjson, List<RequestRef> refs) throws Exception {
        EsHttpClient.Response response = client.bulk(ndjson.toString());
        if (!response.ok()) {
            throw new IllegalStateException("bulk HTTP 失败: " + response.errorSummary());
        }
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(response.body());
        if (result.getParseError() != null) {
            throw new IllegalStateException("bulk 响应无法解析: " + result.getParseError());
        }
        if (result.getItems().size() != refs.size()) {
            throw new IllegalStateException("bulk 响应条数不匹配: 请求 " + refs.size()
                    + " 条，返回 " + result.getItems().size() + " 条");
        }
        for (int i = 0; i < refs.size(); i++) {
            RequestRef ref = refs.get(i);
            EsHttpClient.BulkItemResult item = result.getItems().get(i);
            if (item.isSuccess()) {
                if ("delete".equals(ref.op)) {
                    deleted.inc();
                } else {
                    indexed.inc();
                }
                continue;
            }
            if (item.isVersionConflict()) {
                dedupDrop.inc();      // 已有更新版本，重复/乱序收敛
                continue;
            }
            if (item.isDeleteNotFound()) {
                deleted.inc();        // 本就不存在
                continue;
            }
            if (item.isRetryable()) {
                bulkRetry.inc();
                retry(ref, item);
                continue;
            }
            toDlq(ref.event, item.getErrorType() == null ? "bulk_error" : item.getErrorType(),
                    "status=" + item.getStatus() + ", reason=" + item.getErrorReason());
        }
    }

    /**
     * 429/5xx 单条重试 5 次；仍失败抛异常 → 作业重启 → 从 checkpoint 重放（§7.3）。
     */
    private void retry(RequestRef ref, EsHttpClient.BulkItemResult item) throws Exception {
        long backoff = 200L;
        for (int attempt = 1; attempt <= 5; attempt++) {
            Thread.sleep(backoff);
            backoff = Math.min(backoff * 2, 5000L);
            EsHttpClient.Response response = client.bulk(singleRequest(ref));
            if (!response.ok()) {
                continue;
            }
            EsHttpClient.BulkResult result = EsHttpClient.parseBulk(response.body());
            if (result.getParseError() == null && result.getItems().size() == 1) {
                EsHttpClient.BulkItemResult one = result.getItems().get(0);
                if (one.isSuccess()) {
                    if ("delete".equals(ref.op)) {
                        deleted.inc();
                    } else {
                        indexed.inc();
                    }
                    return;
                }
                if (one.isVersionConflict() || one.isDeleteNotFound()) {
                    dedupDrop.inc();
                    return;
                }
            }
            LOG.warn("bulk 单条重试 {}/5 失败: {} {}", attempt, ref.index, item.getErrorReason());
        }
        throw new IllegalStateException("bulk 重试 5 次仍失败（" + ref.index + "/" + ref.id
                + "），触发作业重启: " + item.getErrorReason());
    }

    private String singleRequest(RequestRef ref) {
        long version = ref.event.getSourceSeq();
        if ("delete".equals(ref.op)) {
            return BulkRequestBuilder.deleteAction(ref.index, ref.id, version);
        }
        return BulkRequestBuilder.indexAction(ref.index, ref.id, version)
                + Json.write(ref.event.getPayload()) + '\n';
    }

    /** 该表前缀下所有月索引；1 小时刷新一次，并始终并入当月（缓存可能漏掉刚建的索引）。 */
    private List<String> indicesOf(TableSpec spec) {
        long now = System.currentTimeMillis();
        CachedIndices cached = indexCache.get(spec.indexPrefix());
        if (cached != null && now - cached.resolvedAt < INDEX_CACHE_TTL_MS) {
            return cached.indices;
        }
        List<String> indices = resolveIndices(spec);
        indexCache.put(spec.indexPrefix(), new CachedIndices(indices, now));
        return indices;
    }

    @SuppressWarnings("unchecked")
    private List<String> resolveIndices(TableSpec spec) {
        List<String> indices = new ArrayList<String>();
        try {
            EsHttpClient.Response response = client.get("/_alias/" + spec.indexPrefix() + "-*");
            if (response.ok()) {
                Map<String, Object> aliases = Json.mapper().readValue(response.body(), Map.class);
                indices.addAll(aliases.keySet());
            } else if (response.status() != 404) {
                LOG.warn("解析 {} 月索引失败，退化为当月单索引: {}", spec.indexPrefix(), response.errorSummary());
            }
        } catch (Exception e) {
            LOG.warn("解析 {} 月索引异常，退化为当月单索引: {}", spec.indexPrefix(), e.getMessage());
        }
        String currentMonth = spec.indexFor(YearMonth.now(BUSINESS_ZONE).toString().replace("-", ""));
        if (!indices.contains(currentMonth)) {
            indices.add(currentMonth);
        }
        java.util.Collections.sort(indices);
        return indices;
    }

    /** 启动时预热：删除是低频路径，不能等第一条删除才去查别名。失败则退化为懒加载。 */
    private void warmUpIndexCache() {
        for (TableSpec spec : SearchTables.all()) {
            try {
                indexCache.put(spec.indexPrefix(), new CachedIndices(resolveIndices(spec), System.currentTimeMillis()));
            } catch (RuntimeException e) {
                LOG.warn("预热 {} 索引缓存失败: {}", spec.indexPrefix(), e.getMessage());
            }
        }
    }

    private void updateLag(ChangeEvent event) {
        String commitTime = event.getCommitTime();
        if (commitTime == null) {
            return;
        }
        try {
            lagMs = Math.max(0L, System.currentTimeMillis() - Instant.parse(commitTime).toEpochMilli());
        } catch (RuntimeException ignored) {
            // commitTime 只用于排障，格式异常不影响写入
        }
    }

    /** DLQ：同步 send().get()，写不进去就抛异常，绝不静默丢（§7.3/§7.4）。 */
    private void toDlq(ChangeEvent event, String type, String reason) {
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("event", event);
        body.put("errorType", type);
        body.put("errorReason", reason);
        body.put("attempts", 1);
        body.put("consumer", consumerId);
        body.put("failedAt", Instant.now().toString());
        try {
            dlq.send(new ProducerRecord<String, String>(dlqTopic, Json.write(body))).get(10, TimeUnit.SECONDS);
            dlqCount.inc();
            LOG.warn("事件进 DLQ: {} - {} ({})", type, reason, event == null ? "-" : event.getEventId());
        } catch (Exception e) {
            throw new IllegalStateException("DLQ 写入失败，停止作业", e);
        }
    }

    @Override
    public void snapshotState(FunctionSnapshotContext context) throws Exception {
        long deadline = System.currentTimeMillis() + FLUSH_TIMEOUT_MS;
        flush(deadline);
        LOG.info("checkpoint {} flush 完成: consumed={} indexed={} deleted={} dedup={} retry={} dlq={} lagMs={}",
                context.getCheckpointId(), consumed.getCount(), indexed.getCount(), deleted.getCount(),
                dedupDrop.getCount(), bulkRetry.getCount(), dlqCount.getCount(), lagMs);
    }

    @Override
    public void initializeState(FunctionInitializationContext context) {
        // 无状态：2 亿 key 的去重状态会撑爆堆，重复/乱序由 external_gte 吸收（§7.2）
    }

    @Override
    public void close() {
        try {
            if (buffer != null && !buffer.isEmpty()) {
                flush(System.currentTimeMillis() + FLUSH_TIMEOUT_MS);
            }
        } catch (Exception e) {
            LOG.warn("关闭前 flush 失败: {}", e.getMessage());
        }
        if (dlq != null) {
            dlq.flush();
            dlq.close(java.time.Duration.ofSeconds(5));
        }
    }

    /** 一条 bulk item 与来源事件的对应关系（按请求顺序配对）。 */
    private static final class RequestRef {
        private final String op;
        private final String index;
        private final String id;
        private final ChangeEvent event;

        private RequestRef(String op, String index, String id, ChangeEvent event) {
            this.op = op;
            this.index = index;
            this.id = id;
            this.event = event;
        }
    }

    /** 月索引缓存。 */
    private static final class CachedIndices {
        private final List<String> indices;
        private final long resolvedAt;

        private CachedIndices(List<String> indices, long resolvedAt) {
            this.indices = indices;
            this.resolvedAt = resolvedAt;
        }
    }
}
