import com.ruoyi.mq.config.Es9DslCompatInterceptor;
import org.apache.http.HttpHost;
import org.elasticsearch.action.index.IndexRequest;
import org.elasticsearch.action.search.SearchRequest;
import org.elasticsearch.action.search.SearchResponse;
import org.elasticsearch.client.RequestOptions;
import org.elasticsearch.client.RestClient;
import org.elasticsearch.client.RestHighLevelClient;
import org.elasticsearch.index.query.BoolQueryBuilder;
import org.elasticsearch.index.query.QueryBuilders;
import org.elasticsearch.search.builder.SearchSourceBuilder;

import java.util.HashMap;
import java.util.Map;

/**
 * 端到端验证：用带 Es9DslCompatInterceptor 的 HLRC 7.17 客户端连 ES9，
 * 用 RangeQueryBuilder（序列化为 from/to 旧语法）查询，验证拦截器改写后查询成功。
 */
public class Es9InterceptorE2E {
    public static void main(String[] args) throws Exception {
        RestHighLevelClient client = new RestHighLevelClient(
                RestClient.builder(new HttpHost("127.0.0.1", 9209, "http"))
                        .setHttpClientConfigCallback(b ->
                                b .addInterceptorLast(new com.ruoyi.mq.config.Es9DslCompatInterceptor() {
                        @Override public void process(org.apache.http.HttpRequest r, org.apache.http.protocol.HttpContext c) {
                            System.out.println("IC called: " + r.getRequestLine().getUri());
                            super.process(r, c);
                            if (r instanceof org.apache.http.HttpEntityEnclosingRequest) {
                                try { java.io.ByteArrayOutputStream o=new java.io.ByteArrayOutputStream();
                                  ((org.apache.http.HttpEntityEnclosingRequest)r).getEntity().writeTo(o);
                                  System.out.println("IC body: "+new String(o.toByteArray())); } catch(Exception e){}
                            }
                        }
                    }))
        );

        // 测试数据已由 curl 预先索引并 refresh，这里只验证查询路径
        // HLRC 7.17 RangeQueryBuilder -> 序列化为 from/to/include_lower（ES9 原生拒绝）
        BoolQueryBuilder bool = QueryBuilders.boolQuery();
        bool.filter(QueryBuilders.rangeQuery("snapshottime")
                .format("yyyy-MM-dd HH:mm:ss")
                .gte("2026-12-01 00:00:00")
                .lte("2026-12-31 00:00:00"));
        bool.must(QueryBuilders.wildcardQuery("platenumber.keyword", "*KUMQDT*"));
        SearchSourceBuilder sb = new SearchSourceBuilder().query(bool);
        System.out.println("生成的 DSL（含旧 from/to 语法）: " + sb.toString());
        SearchResponse resp = client.search(new SearchRequest("es9_e2e").source(sb), RequestOptions.DEFAULT);
        System.out.println("查询成功, hits=" + resp.getHits().getTotalHits().value);
        client.close();
    }
}
