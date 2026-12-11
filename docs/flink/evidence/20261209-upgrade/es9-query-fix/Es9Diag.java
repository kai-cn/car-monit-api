import org.apache.http.HttpHost;
import org.apache.http.HttpRequest;
import org.apache.http.HttpRequestInterceptor;
import org.apache.http.protocol.HttpContext;
import org.apache.http.impl.nio.client.HttpAsyncClientBuilder;
import org.elasticsearch.client.RestClient;
import org.elasticsearch.client.RestClientBuilder;
import org.elasticsearch.client.Request;
import org.elasticsearch.client.Response;
public class Es9Diag {
  public static void main(String[] a) throws Exception {
    RestClient rc = RestClient.builder(new HttpHost("127.0.0.1",9209,"http"))
      .setHttpClientConfigCallback(new RestClientBuilder.HttpClientConfigCallback(){
        public HttpAsyncClientBuilder customizeHttpClient(HttpAsyncClientBuilder b) {
          b.addInterceptorLast(new HttpRequestInterceptor(){
            public void process(HttpRequest r, HttpContext c){ System.out.println("INTERCEPTOR CALLED: "+r.getRequestLine()); }
          });
          return b;
        }
      }).build();
    Response resp = rc.performRequest(new Request("GET","/"));
    System.out.println("STATUS="+resp.getStatusLine());
    rc.close();
  }
}
