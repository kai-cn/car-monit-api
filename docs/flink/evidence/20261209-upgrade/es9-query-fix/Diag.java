import com.ruoyi.mq.config.Es9DslCompatInterceptor;
import org.apache.http.client.methods.HttpPost;
import org.apache.http.entity.ByteArrayEntity;
import org.apache.http.nio.entity.NByteArrayEntity;
import java.io.ByteArrayOutputStream;
public class Diag {
  public static void main(String[] a) throws Exception {
    String body="{\"query\":{\"bool\":{\"filter\":[{\"range\":{\"t\":{\"from\":\"1\",\"to\":\"2\",\"include_lower\":true}}}]}}}";
    HttpPost p=new HttpPost("/x/_search?typed_keys=true");
    p.setEntity(new NByteArrayEntity(body.getBytes()));
    new Es9DslCompatInterceptor().process(p,null);
    ByteArrayOutputStream o=new ByteArrayOutputStream(); p.getEntity().writeTo(o);
    System.out.println("AFTER: "+new String(o.toByteArray()));
  }
}
