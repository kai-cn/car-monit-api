import org.elasticsearch.index.query.BoolQueryBuilder;
import org.elasticsearch.index.query.QueryBuilders;
import org.elasticsearch.search.builder.SearchSourceBuilder;

public class HlrcDslDump {
    public static void main(String[] args) {
        BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();
        boolQuery.filter(QueryBuilders.rangeQuery("snapshottime")
                .format("yyyy-MM-dd HH:mm:ss")
                .gte("2026-11-10 00:00:00")
                .lte("2026-12-11 00:00:00"));
        boolQuery.must(QueryBuilders.wildcardQuery("platenumber.keyword", "*FV948D*"));
        SearchSourceBuilder sb = new SearchSourceBuilder().query(boolQuery);
        System.out.println(sb.toString());
    }
}
