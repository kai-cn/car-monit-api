package com.ruoyi.mq.config;

import co.elastic.clients.elasticsearch.ElasticsearchClient;
import co.elastic.clients.elasticsearch._types.FieldValue;
import co.elastic.clients.elasticsearch._types.Refresh;
import co.elastic.clients.elasticsearch._types.SortOrder;
import co.elastic.clients.elasticsearch._types.aggregations.Aggregate;
import co.elastic.clients.elasticsearch._types.aggregations.StringTermsBucket;
import co.elastic.clients.elasticsearch._types.query_dsl.Query;
import co.elastic.clients.elasticsearch.core.BulkRequest;
import co.elastic.clients.elasticsearch.core.BulkResponse;
import co.elastic.clients.elasticsearch.core.ScrollResponse;
import co.elastic.clients.elasticsearch.core.SearchRequest;
import co.elastic.clients.elasticsearch.core.SearchResponse;
import co.elastic.clients.elasticsearch.core.bulk.BulkOperation;
import co.elastic.clients.elasticsearch.core.search.Hit;
import co.elastic.clients.json.jackson.JacksonJsonpMapper;
import co.elastic.clients.transport.rest_client.RestClientTransport;
import org.apache.http.HttpHost;
import org.apache.http.entity.ContentType;
import org.apache.http.nio.entity.NStringEntity;
import org.elasticsearch.client.Request;
import org.elasticsearch.client.Response;
import org.elasticsearch.client.RestClient;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * ES 9.5.7 真实集群冒烟：验证迁移后的 EsClient / EsDsl 全链路可用。
 *
 * <p>默认跳过（不污染常规单测），手动执行：
 * {@code mvn -pl pro-business-api -am test -Dtest=Es9LiveSmokeIT -Des.live=true -Dsurefire.failIfNoSpecifiedTests=false}
 * 要求本地 127.0.0.1:9200 有 ES 9.x（WSL es9 容器即可）。</p>
 */
@EnabledIfSystemProperty(named = "es.live", matches = "true")
class Es9LiveSmokeIT {

    private static final String INDEX = "es9-migration-smoke";

    @Test
    void fullClientRoundTripAgainstEs9() throws Exception {
        RestClient restClient = RestClient.builder(new HttpHost("127.0.0.1", 9200, "http")).build();
        RestClientTransport transport = new RestClientTransport(restClient, new JacksonJsonpMapper());
        ElasticsearchClient client = new ElasticsearchClient(transport);
        EsClient es = new EsClient(client, restClient);

        try {
            assertTrue(es.ping(), "ES ping 应成功");

            // 1) 清理并重建索引（mapping 显式 keyword/date/long）
            if (client.indices().exists(e -> e.index(INDEX)).value()) {
                client.indices().delete(d -> d.index(INDEX));
            }
            client.indices().create(c -> c.index(INDEX).mappings(m -> m
                    .properties("plate", p -> p.keyword(k -> k))
                    .properties("ts", p -> p.date(d -> d.format("yyyy-MM-dd HH:mm:ss")))
                    .properties("fee", p -> p.long_(l -> l))));

            // 2) Bulk 写入（幂等 _id）
            List<BulkOperation> ops = new ArrayList<>();
            for (int i = 1; i <= 5; i++) {
                Map<String, Object> doc = new HashMap<>();
                doc.put("plate", "赣A1234" + i);
                doc.put("ts", "2026-12-16 10:00:0" + i);
                doc.put("fee", i * 100L);
                final String id = "doc-" + i;
                ops.add(BulkOperation.of(op -> op.index(i2 -> i2.index(INDEX).id(id).document(doc))));
            }
            BulkResponse bulk = client.bulk(b -> b.operations(ops).refresh(Refresh.True));
            String bulkErr = bulk.errors() ? bulk.items().stream()
                    .filter(it -> it.error() != null)
                    .map(it -> it.id() + ":" + it.error().reason())
                    .findFirst().orElse("unknown") : "";
            assertFalse(bulk.errors(), "bulk 不应有错误: " + bulkErr);

            // 3) range(gte/lte) + wildcard + sort + trackTotalHits
            Query bool = EsDsl.bool()
                    .filter(EsDsl.range("ts")
                            .format("yyyy-MM-dd HH:mm:ss")
                            .gte("2026-12-16 10:00:02")
                            .lte("2026-12-16 10:00:04").query())
                    .must(EsDsl.wildcard("plate", "赣A1234*"))
                    .build();
            SearchRequest searchReq = new SearchRequest.Builder()
                    .index(INDEX)
                    .query(bool)
                    .sort(EsDsl.sortField("fee", true))
                    .size(10)
                    .trackTotalHits(t -> t.enabled(true))
                    .build();
            SearchResponse<Map> resp = client.search(searchReq, Map.class);
            assertEquals(3, resp.hits().total().value(), "范围+通配应命中 3 条");
            assertEquals("doc-4", resp.hits().hits().get(0).id(), "fee 降序第一条应为 doc-4");

            // 4) 聚合：terms + 子 value_count
            SearchRequest aggReq = new SearchRequest.Builder()
                    .index(INDEX)
                    .size(0)
                    .aggregations("by_plate", a -> {
                        a.terms(t -> t.field("plate").size(10));
                        a.aggregations("fee_sum", sub -> sub.sum(s -> s.field("fee")));
                        return a;
                    })
                    .build();
            SearchResponse<Map> aggResp = client.search(aggReq, Map.class);
            Aggregate agg = aggResp.aggregations().get("by_plate");
            assertNotNull(agg);
            assertTrue(agg.isSterms());
            List<StringTermsBucket> buckets = agg.sterms().buckets().array();
            assertEquals(5, buckets.size(), "按车牌分桶应为 5 桶");
            assertEquals(1, buckets.get(0).docCount(), "每块车牌唯一，单桶 doc_count 应为 1");

            // 5) scroll 遍历全部
            SearchRequest scrollReq = new SearchRequest.Builder()
                    .index(INDEX)
                    .size(2)
                    .sort(EsDsl.sortField("fee", false))
                    .scroll(t -> t.time("30s"))
                    .build();
            SearchResponse<Map> first = client.search(scrollReq, Map.class);
            String scrollId = first.scrollId();
            List<Hit<Map>> hits = first.hits().hits();
            int total = 0;
            while (!hits.isEmpty()) {
                total += hits.size();
                final String sid = scrollId;
                ScrollResponse<Map> next = client.scroll(s -> s.scrollId(sid).scroll(t -> t.time("30s")), Map.class);
                scrollId = next.scrollId();
                hits = next.hits().hits();
            }
            final String clearSid = scrollId;
            client.clearScroll(c -> c.scrollId(clearSid));
            assertEquals(5, total, "scroll 应遍历 5 条");

            // 6) PIT + search_after 深分页
            String pitId = client.openPointInTime(o -> o.index(INDEX).keepAlive(t -> t.time("1m"))).id();
            assertNotNull(pitId);
            try {
                SearchRequest pitReq = new SearchRequest.Builder()
                        .size(2)
                        .query(EsDsl.range("fee").gte(0).query())
                        .pit(p -> p.id(pitId).keepAlive(t -> t.time("1m")))
                        .sort(EsDsl.sortField("fee", false))
                        .searchAfter(List.of(FieldValue.of(0)))
                        .build();
                SearchResponse<Map> pitResp = client.search(pitReq, Map.class);
                assertEquals(2, pitResp.hits().hits().size());
                List<FieldValue> after = new ArrayList<>();
                for (Object v : pitResp.hits().hits().get(1).sort()) {
                    after.add(v instanceof FieldValue ? (FieldValue) v : FieldValue.of(v));
                }
                SearchRequest pitReq2 = new SearchRequest.Builder()
                        .size(2)
                        .query(EsDsl.range("fee").gte(0).query())
                        .pit(p -> p.id(pitId).keepAlive(t -> t.time("1m")))
                        .sort(EsDsl.sortField("fee", false))
                        .searchAfter(after)
                        .build();
                SearchResponse<Map> pitResp2 = client.search(pitReq2, Map.class);
                assertEquals(2, pitResp2.hits().hits().size());
                assertEquals("doc-3", pitResp2.hits().hits().get(0).id(), "第二页第一条应为 doc-3");
            } finally {
                client.closePointInTime(c -> c.id(pitId));
            }

            // 7) 别名（低层 REST，与 TrafficEsIndexService/EsIndexManageService 一致）
            Request aliasReq = new Request("POST", "/_aliases");
            aliasReq.setEntity(new NStringEntity(
                    "{\"actions\":[{\"add\":{\"index\":\"" + INDEX + "\",\"alias\":\"" + INDEX + "-read\"}}]}",
                    ContentType.APPLICATION_JSON));
            Response aliasResp = restClient.performRequest(aliasReq);
            assertEquals(200, aliasResp.getStatusLine().getStatusCode());
            assertTrue(client.indices().existsAlias(e -> e.name(INDEX + "-read")).value());

            // 8) 清理
            client.indices().delete(d -> d.index(INDEX));
            assertFalse(client.indices().exists(e -> e.index(INDEX)).value());
            System.out.println("[Es9LiveSmokeIT] PASS: bulk/search/agg/scroll/PIT/alias 全链路通过");
        } finally {
            es.close();
        }
    }
}
