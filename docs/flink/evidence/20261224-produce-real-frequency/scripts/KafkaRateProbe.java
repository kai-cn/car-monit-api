import org.apache.kafka.clients.consumer.*;
import org.apache.kafka.common.serialization.StringDeserializer;
import java.time.Duration;
import java.util.*;
import java.io.*;

public class KafkaRateProbe {
    static double cv(long[] arr) {
        if (arr.length == 0) return 0;
        double m = 0; for (long v : arr) m += v; m /= arr.length;
        double var = 0; for (long v : arr) var += (v-m)*(v-m);
        return m == 0 ? 0 : Math.sqrt(var / arr.length) / m;
    }
    public static void main(String[] args) throws Exception {
        String out = args[0];
        long durationSec = Long.parseLong(args[1]);
        String topic = args.length > 2 ? args[2] : "device-raw-data";
        Properties p = new Properties();
        p.put("bootstrap.servers", "127.0.0.1:9092");
        p.put("group.id", "rate-probe-" + System.currentTimeMillis());
        p.put("key.deserializer", StringDeserializer.class.getName());
        p.put("value.deserializer", StringDeserializer.class.getName());
        p.put("auto.offset.reset", "earliest");
        p.put("enable.auto.commit", "true");
        KafkaConsumer<String, String> c = new KafkaConsumer<>(p);
        c.subscribe(Collections.singletonList(topic));
        long start = System.currentTimeMillis();
        Map<Long, Long> buckets100 = new TreeMap<>();
        long total = 0;
        while (System.currentTimeMillis() - start < durationSec * 1000L) {
            ConsumerRecords<String, String> recs = c.poll(Duration.ofMillis(50));
            for (ConsumerRecord<String, String> r : recs) {
                long b = r.timestamp() / 100L; // 100ms bucket by Kafka producer timestamp
                buckets100.merge(b, 1L, Long::sum);
                total++;
            }
        }
        c.close();
        if (buckets100.isEmpty()) { System.out.println("EMPTY"); return; }
        long minB = Collections.min(buckets100.keySet());
        long maxB = Collections.max(buckets100.keySet());
        int n100 = (int)(maxB - minB + 1);
        long[] b100 = new long[n100];
        for (Map.Entry<Long, Long> e : buckets100.entrySet()) b100[(int)(e.getKey()-minB)] = e.getValue();
        // per-second sums from 100ms buckets
        int nSec = n100 / 10;
        long[] sec = new long[nSec];
        for (int i=0;i<nSec;i++) { long s=0; for(int j=0;j<10;j++) s+=b100[i*10+j]; sec[i]=s; }
        // steady window: exclude first 10s ramp-up and last 3s tail
        int skip = Math.min(100, n100/5);
        long[] steady100 = Arrays.copyOfRange(b100, skip, Math.max(skip+1, n100-30));
        int secSkip = Math.min(10, nSec/5);
        long[] steadySec = Arrays.copyOfRange(sec, secSkip, Math.max(secSkip+1, nSec-3));
        double m100 = Arrays.stream(steady100).average().orElse(0);
        double max100 = Arrays.stream(steady100).max().orElse(0);
        long meanSec = (long) Arrays.stream(steadySec).average().orElse(0);

        try (PrintWriter w = new PrintWriter(new OutputStreamWriter(new FileOutputStream(out), "UTF-8"))) {
            w.println("{");
            w.println("  \"topic\": \"" + topic + "\",");
            w.println("  \"totalReceived\": " + total + ",");
            w.printf(Locale.US, "  \"steadyPerSecondMean\": %.2f, \"steadyPerSecondCv\": %.4f,%n", Arrays.stream(steadySec).average().orElse(0), cv(steadySec));
            w.printf(Locale.US, "  \"steadyPer100msMean\": %.2f, \"steadyPer100msCv\": %.4f, \"steadyPer100msMax\": %.0f, \"steadyPer100msMaxOverMean\": %.2f,%n", m100, cv(steady100), max100, m100>0 ? max100/m100 : 0);
            w.print("  \"perSecond\": [");
            for (int i=0;i<nSec;i++) { if(i>0) w.print(", "); w.print("["+i+","+sec[i]+"]"); }
            w.println("]\n}");
        }
        System.out.printf("PROBE topic=%s total=%d secMean=%.1f secCV=%.3f 100msCV=%.3f 100msMaxOverMean=%.2f%n",
                topic, total, Arrays.stream(steadySec).average().orElse(0), cv(steadySec), cv(steady100), m100>0?max100/m100:0);
    }
}
