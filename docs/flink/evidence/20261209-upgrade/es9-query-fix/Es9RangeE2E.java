import com.ruoyi.mq.config.Es9RangeQueryBuilder;
import org.apache.http.HttpHost;
import org.elasticsearch.index.query.BoolQueryBuilder;
import org.elasticsearch.index.query.QueryBuilders;
import org.elasticsearch.client.RestClient;
import org.elasticsearch.client.RestHighLevelClient;
import org.elasticsearch.client.RequestOptions;
import org.elasticsearch.action.search.SearchRequest;
import org.elasticsearch.action.search.SearchResponse;
import org.elasticsearch.search.builder.SearchSourceBuilder;
public class Es9RangeE2E {
  public static void main(String[] a) throws Exception {
    RestHighLevelClient c = new RestHighLevelClient(RestClient.builder(new HttpHost("127.0.0.1",9209,"http")));
    BoolQueryBuilder b = QueryBuilders.boolQuery();
    b.filter(Es9RangeQueryBuilder.range("snapshottime").format("yyyy-MM-dd HH:mm:ss")
              .gte("2026-12-01 00:00:00").lte("2026-12-31 00:00:00"));
    b.must(QueryBuilders.wildcardQuery("platenumber.keyword","*KUMQDT*"));
    SearchSourceBuilder sb = new SearchSourceBuilder().query(b);
    System.out.println("DSL: " + sb.toString());
    SearchResponse r = c.search(new SearchRequest("es9_e2e").source(sb), RequestOptions.DEFAULT);
    System.out.println("OK hits=" + r.getHits().getTotalHits().value);
    c.close();
  }
}
