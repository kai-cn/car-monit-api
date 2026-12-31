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
import com.ruoyi.flink.common.search.Opt2RowHydrator;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.apache.flink.metrics.Gauge;
import org.apache.flink.metrics.MetricGroup;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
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
public final class EsBulkSink implements Sink<ChangeEvent>, SinkWriter<ChangeEvent> {

    private static final Logger LOG = LoggerFactory.getLogger(EsBulkSink.class);

    /** checkpoint flush 预算：超过即让 checkpoint 失败，由上一轮 checkpoint 重放。 */
    private static final long FLUSH_TIMEOUT_MS = 30000L;
    /** 单个 bulk 请求上限（§7.1：500 条 / 5MB / 1s，任一先到即发）。 */
    private static final int MAX_BULK_BYTES = 5 * 1024 * 1024;
    /** 删除索引列表刷新间隔：月索引每月新增，缓存不能永久有效。 */
    private static final long INDEX_CACHE_TTL_MS = 60000L;
    /** 空索引列表的负缓存只保留 5s：避免启动预热时 ES 尚无索引，导致后续 1 小时 DELETE 发 0 个请求。 */
    private static final long EMPTY_INDEX_CACHE_TTL_MS = 5000L;
    private static final ZoneId BUSINESS_ZONE = ZoneId.of("Asia/Shanghai");

    private final String esUrl;
    private final String esUser;
    private final String esPassword;
    private final String bootstrap;
    private final String dlqTopic;
    private final int batchSize;
    private final long flushIntervalMs;
    /** 整行回查（opt2 投影）：为空时不启用，退回「事件 payload 即文档」的旧行为。 */
    private final String jdbcUrl;
    private final String jdbcUser;
    private final String jdbcPassword;
    private final String schema;
    private transient Opt2RowHydrator hydrator;

    private transient EsHttpClient client;
    private transient KafkaProducer<String, String> dlq;
    private transient List<ChangeEvent> buffer;
    private transient Map<String, CachedIndices> indexCache;
    private transient long lastFlushAt;
    /** §7.6 指标：consumed/indexed/deleted/stale_reject/bulk_retry/dlq。 */
    private transient Counter consumed;
    private transient Counter indexed;
    private transient Counter deleted;
    private transient Counter staleReject;
    private transient Counter bulkRetry;
    private transient Counter dlqCount;
    /** 最近一条事件的 ingest 延迟（now - commitTime），受时钟漂移影响，只作趋势。 */
    private transient volatile long lagMs;
    private transient String consumerId;

    public EsBulkSink(String esUrl, String esUser, String esPassword, String bootstrap, String dlqTopic,
                      int batchSize, long flushIntervalMs) {
        this(esUrl, esUser, esPassword, bootstrap, dlqTopic, batchSize, flushIntervalMs,
                null, null, null, null);
    }

    public EsBulkSink(String esUrl, String esUser, String esPassword, String bootstrap, String dlqTopic,
                      int batchSize, long flushIntervalMs,
                      String jdbcUrl, String jdbcUser, String jdbcPassword, String schema) {
        this.esUrl = esUrl;
        this.esUser = esUser;
        this.esPassword = esPassword;
        this.bootstrap = bootstrap;
        this.dlqTopic = dlqTopic;
        this.batchSize = batchSize;
        this.flushIntervalMs = flushIntervalMs;
        this.jdbcUrl = jdbcUrl;
        this.jdbcUser = jdbcUser;
        this.jdbcPassword = jdbcPassword;
        this.schema = schema;
    }

    @Override
    public SinkWriter<ChangeEvent> createWriter(WriterInitContext context) {
        init(context);
        return this;
    }

    private void init(WriterInitContext context) {
        client = new EsHttpClient(esUrl, esUser, esPassword, 3000, 30000);
        buffer = new ArrayList<ChangeEvent>(batchSize + 1);
        indexCache = new HashMap<String, CachedIndices>();
        lastFlushAt = System.currentTimeMillis();
        consumerId = "search-sync-v2/" + context.getTaskInfo().getIndexOfThisSubtask();
        MetricGroup metrics = context.metricGroup();
        consumed = metrics.counter("consumed");
        indexed = metrics.counter("indexed");
        deleted = metrics.counter("deleted");
        // 409 计数：说明有事件被更大版本挡住。正常乱序也会命中（不是故障），看**速率**。
        // 注意：没有「重复事件被吸收」的计数器——index 请求在 ES 侧不返回 noop
        // （noop 只属于 _update + detect_noop），同版本重复写会真的重写并推进 _seq_no，
        // 服务端不提供任何可观测的去重信号。重复率只能从 Kafka 侧按 eventId 采样，见 §7.6。
        staleReject = metrics.counter("stale_reject");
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
        if (jdbcUrl != null && !jdbcUrl.trim().isEmpty()) {
            try {
                hydrator = new Opt2RowHydrator(jdbcUrl, jdbcUser, jdbcPassword, schema);
                LOG.info("整行回查已启用（CDC/Outbox 事件 index 前按主键从 PG 重建完整文档）");
            } catch (Exception e) {
                throw new IllegalStateException("初始化整行回查失败: " + e.getMessage(), e);
            }
        }
        warmUpIndexCache();
    }

    @Override
    public void write(ChangeEvent event, SinkWriter.Context context) throws IOException {
        try {
            consumed.inc();
            updateLag(event);
            hydrate(event);
            buffer.add(event);
            long now = System.currentTimeMillis();
            if (buffer.size() >= batchSize || now - lastFlushAt >= flushIntervalMs) {
                flush(now + FLUSH_TIMEOUT_MS);
                lastFlushAt = now;
            }
        } catch (Exception e) {
            throw new IOException("ES 写入失败: " + e.getMessage(), e);
        }
    }

    /**
     * 整行回查：INSERT/UPDATE 在 index 前用 PG 当前整行重建文档。
     * 只投影事件 payload 会缺 plate_norm/plate_color_code/payfee/gantryid 等查询字段，
     * 而 ES 用 index 整文档替换，所以必须回查；查不到（并发删除）保留事件 payload 兜底。
     */
    private void hydrate(ChangeEvent event) {
        if (hydrator == null || event.isDelete()) {
            return;
        }
        TableSpec spec = SearchTables.byLogical(event.getTable());
        if (spec == null) {
            return;
        }
        try {
            Map<String, Object> row = hydrator.load(spec, event.getPrimaryKey());
            if (row == null) {
                LOG.warn("整行回查未命中（可能已删除）table={} pk={}，沿用事件 payload",
                        event.getTable(), event.getPrimaryKey());
                return;
            }
            Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
            if (doc != null) {
                event.setPayload(doc);
            }
        } catch (Exception e) {
            LOG.warn("整行回查失败 table={} pk={}: {}，沿用事件 payload",
                    event.getTable(), event.getPrimaryKey(), e.getMessage());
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
        // 按 UTF-8 字节计（不是字符数）：中文车牌/地址下一个字符 3 字节，按 length() 会低估 3 倍
        long bytes = 0L;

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
                    String action = BulkRequestBuilder.deleteAction(index, docId, event.getSourceSeq());
                    ndjson.append(action);
                    bytes += action.length();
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
            String action = BulkRequestBuilder.indexAction(index, docId, event.getSourceSeq());
            String source = Json.write(doc);
            ndjson.append(action).append(source).append('\n');
            bytes += action.length() + source.getBytes(java.nio.charset.StandardCharsets.UTF_8).length + 1;
            refs.add(new RequestRef("index", index, docId, event));

            if (bytes >= MAX_BULK_BYTES) {
                send(ndjson, refs);
                ndjson.setLength(0);
                bytes = 0L;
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
        // 一条删除会按「该前缀下所有月索引」放大成多个 bulk item（其余 404），
        // 计数器要按**文档**算，不能按 item 算，否则一条删除会让 deleted 涨 4~36。
        java.util.Set<String> deletedDocs = new java.util.HashSet<String>();
        for (int i = 0; i < refs.size(); i++) {
            RequestRef ref = refs.get(i);
            EsHttpClient.BulkItemResult item = result.getItems().get(i);
            if (item.isSuccess()) {
                if ("delete".equals(ref.op)) {
                    if (deletedDocs.add(ref.id)) {
                        deleted.inc();
                    }
                } else {
                    indexed.inc();
                }
                continue;
            }
            if (item.isVersionConflict()) {
                // external_gte 的语义是「version >= 当前版本才写入」，所以 409 只可能是一种情况：
                // 我们带的版本比库里小（current > ours）；相等时 ES 直接接受，不会 409。
                //
                // 因此 409 **不能**用来区分「正常乱序」和「版本被污染」——两者的响应完全一样：
                //   · 正常乱序：v10 比 v11 晚到（多分区/重放/并发），被挡住是对的，最终一致；
                //   · 版本污染：别的生产者发了更大的号（多 relay 抢跑、outbox 重建后回退），
                //     该 pk 会永久停更，但现象与乱序一模一样。
                // 这里只计数 + 采样，不做因果判断；真污染靠两条独立手段发现：
                //   ① §8 对账（源端 sourceSeq vs 文档 _version 不一致即污染）；
                //   ② 写入侧约束「同一 pk 的 version 必须单调」，版本在 outbox 写入时由序列分配（§5.2）。
                // 告警看 stale_reject 的**速率**：乱序是偶发、有界；污染会持续且集中在少数 pk。
                staleReject.inc();
                long current = parseCurrentVersion(item.getErrorReason());
                if (staleReject.getCount() <= 5) {
                    LOG.warn("事件被更高版本挡住：docId={} 现有版本 {} > 本次 {}（source={}）；"
                                    + "偶发为正常乱序，持续出现需查版本单调性",
                            ref.id, current, ref.event.getSourceSeq(), ref.event.getSource());
                }
                continue;
            }
            if (item.isDeleteNotFound()) {
                // 本就不存在：同一条删除在别的月索引里已经命中，这里不再重复计数
                if (deletedDocs.add(ref.id)) {
                    deleted.inc();
                }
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
    /** 从 409 的 reason 里取「current version [N]」；取不到返回 -1。 */
    private static long parseCurrentVersion(String reason) {
        if (reason == null) {
            return -1L;
        }
        int at = reason.indexOf("current version [");
        if (at < 0) {
            return -1L;
        }
        int start = at + "current version [".length();
        int end = reason.indexOf(']', start);
        if (end < 0) {
            return -1L;
        }
        try {
            return Long.parseLong(reason.substring(start, end).trim());
        } catch (NumberFormatException e) {
            return -1L;
        }
    }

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
                if (one.isVersionConflict()) {
                    // 重试后仍 409 = 期间被更高版本抢先写入，事件已过期，属于正常收敛（见 send() 的注释）
                    staleReject.inc();
                    return;
                }
                if (one.isDeleteNotFound()) {
                    deleted.inc();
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

    /** 该表前缀下所有已存在月索引；非空缓存 60s 刷新，空列表负缓存 5s 刷新（不补不存在的索引，避免 ES 自动建无模板索引）。 */
    private List<String> indicesOf(TableSpec spec) {
        long now = System.currentTimeMillis();
        CachedIndices cached = indexCache.get(spec.indexPrefix());
        long ttl = cached != null && cached.indices.isEmpty() ? EMPTY_INDEX_CACHE_TTL_MS : INDEX_CACHE_TTL_MS;
        if (cached != null && now - cached.resolvedAt < ttl) {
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
            // 必须按「索引名」通配枚举（/{prefix}-*/_alias），不能按别名枚举（/_alias/{prefix}-*）：
            // backfill/bulk 会自动创建历史月索引，它们可能还没挂别名，按别名查会漏掉 → 删除漏、对账漏。
            EsHttpClient.Response response = client.get("/" + spec.indexPrefix() + "-*/_alias");
            if (response.ok()) {
                Map<String, Object> aliases = Json.mapper().readValue(response.body(), Map.class);
                indices.addAll(aliases.keySet());
            } else if (response.status() != 404) {
                // 404 = 还没有任何月索引，正常。其它失败必须抛：删除是低频路径，
                // 退化到「当月单索引」会让其它月的同 _id 文档永久残留，而且是静默的。
                // 抛出去让 checkpoint 重放，比「起得来但删不干净」正确。
                throw new IllegalStateException("解析 " + spec.indexPrefix() + " 月索引失败: "
                        + response.status() + " " + response.errorSummary());
            }
        } catch (java.io.IOException e) {
            throw new IllegalStateException("解析 " + spec.indexPrefix() + " 月索引异常: " + e.getMessage(), e);
        }
        // 这里**不能**无条件补当月索引：ES 对 delete 一个不存在的索引会返回 404，
        // 但会顺手把该索引创建出来（0 文档、动态 mapping），于是
        //   ① 绕过了 es-admin 的模板/ILM 记账；② 之后写入落到无模板索引，dynamic:strict 失效。
        // 当月索引不存在 = 该月还没有任何文档，本来就没有可删的，跳过即可。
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

    /**
     * checkpoint 前由 runtime 调用，语义等价于 1.x 的 {@code CheckpointedFunction.snapshotState}：
     * 超时即抛 IOException 让 checkpoint 失败，由上一轮重放，不丢数据。
     * 无算子状态——2 亿 key 的去重状态会撑爆堆，重复/乱序由 external_gte 吸收（§7.2）。
     */
    @Override
    public void flush(boolean endOfInput) throws IOException {
        long deadline = System.currentTimeMillis() + FLUSH_TIMEOUT_MS;
        try {
            flush(deadline);
        } catch (Exception e) {
            throw new IOException("ES bulk flush 失败: " + e.getMessage(), e);
        }
        LOG.info("checkpoint flush 完成: consumed={} indexed={} deleted={} staleReject={} retry={} dlq={} lagMs={}",
                consumed.getCount(), indexed.getCount(), deleted.getCount(),
                staleReject.getCount(), bulkRetry.getCount(), dlqCount.getCount(), lagMs);
    }

    @Override
    public void close() {
        try {
            if (buffer != null && !buffer.isEmpty()) {
                flush(System.currentTimeMillis() + FLUSH_TIMEOUT_MS);
            }
        } catch (Exception e) {
            // 关闭前 flush 失败意味着这批事件随算子一起消失，且没有 checkpoint 能再重放它们。
            // 只打一行 warn（原来的写法）会把「丢了多少条」藏起来，必须带上条数并升到 ERROR。
            int lost = buffer == null ? 0 : buffer.size();
            LOG.error("关闭前 flush 失败，{} 条事件未写入 ES（这批数据不会被 checkpoint 重放）: {}",
                    lost, e.getMessage(), e);
        }
        // 收尾时把累计计数打出来，便于和 checkpoint 日志对账，确认没有静默丢弃
        LOG.info("EsBulkSink 关闭: consumed={} indexed={} deleted={} staleReject={} retry={} dlq={}",
                consumed.getCount(), indexed.getCount(), deleted.getCount(),
                staleReject.getCount(), bulkRetry.getCount(), dlqCount.getCount());
        if (dlq != null) {
            dlq.flush();
            dlq.close(java.time.Duration.ofSeconds(5));
        }
        if (hydrator != null) {
            try {
                hydrator.close();
            } catch (Exception ignore) {
                // ignore
            }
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
