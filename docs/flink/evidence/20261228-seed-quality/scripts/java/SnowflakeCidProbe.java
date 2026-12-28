import com.ruoyi.flink.common.id.SnowflakeIdGenerator;

import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 实测：现有 64 位雪花生成器能否承担 zdata_trail_fitting.cid。
 * 1) 单实例 N 个：唯一性、单调性、吞吐、单毫秒容量（虚拟时钟按 4096/ms 推进，符合真实上限）；
 * 2) 1024 个 worker 同毫秒各发 10000 个：跨 worker 唯一性。
 */
public class SnowflakeCidProbe {
    public static void main(String[] args) {
        long fixed = 1_760_000_000_000L;
        int n = args.length > 0 ? Integer.parseInt(args[0]) : 5_000_000;

        AtomicLong calls = new AtomicLong();
        SnowflakeIdGenerator gen = new SnowflakeIdGenerator(1, SnowflakeIdGenerator.EPOCH_MS, 5,
                () -> fixed + calls.getAndIncrement() / 4096, 0L);
        Set<Long> seen = new HashSet<>(n * 2);
        long min = Long.MAX_VALUE, max = Long.MIN_VALUE;
        long dup = 0, notMonotonic = 0, prev = Long.MIN_VALUE;
        long t0 = System.nanoTime();
        for (int i = 0; i < n; i++) {
            long id = gen.nextId();
            if (!seen.add(id)) dup++;
            if (id < prev) notMonotonic++;
            prev = id;
            if (id < min) min = id;
            if (id > max) max = id;
        }
        long ns = System.nanoTime() - t0;
        System.out.printf("single_worker n=%d distinct=%d dup=%d not_monotonic=%d throughput=%.0f ids/s ns_per_id=%.1f%n",
                n, seen.size(), dup, notMonotonic, n * 1e9 / ns, ns / (double) n);
        SnowflakeIdGenerator.Decoded d = gen.decode(max);
        System.out.printf("sample min=%d max=%d decoded_max(ts=%d worker=%d seq=%d) logical_span_ms=%d%n",
                min, max, d.timestampMs(), d.workerId(), d.sequence(),
                (max >>> SnowflakeIdGenerator.TIMESTAMP_SHIFT) - (min >>> SnowflakeIdGenerator.TIMESTAMP_SHIFT));
        System.out.printf("bits: timestamp_span_ms=%d usable_years_from_2024=%.1f%n",
                (1L << 41) - 1, ((1L << 41) - 1) / 86400000.0 / 365.25);
        System.out.printf("capacity: per_worker_per_ms=%d 1024_workers_per_ms=%d 1024_workers_per_sec=%d%n",
                1 << 12, 1024L * (1 << 12), 1024L * (1 << 12) * 1000);

        int workers = 1024, perWorker = 10000;
        SnowflakeIdGenerator[] gens = new SnowflakeIdGenerator[workers];
        for (int w = 0; w < workers; w++) {
            final int worker = w;
            AtomicLong c = new AtomicLong();
            gens[w] = new SnowflakeIdGenerator(worker, SnowflakeIdGenerator.EPOCH_MS, 5,
                    () -> fixed + c.getAndIncrement() / 4096, 0L);
        }
        Set<Long> cross = new HashSet<>(workers * perWorker * 2);
        long dupCross = 0;
        long t1 = System.nanoTime();
        for (int i = 0; i < perWorker; i++) {
            for (int w = 0; w < workers; w++) {
                long id = gens[w].nextId();
                if (!cross.add(id)) dupCross++;
            }
        }
        long ns2 = System.nanoTime() - t1;
        System.out.printf("multi_worker %d x %d = %d ids distinct=%d dup=%d throughput=%.0f ids/s%n",
                workers, perWorker, (long) workers * perWorker, cross.size(), dupCross,
                (double) workers * perWorker * 1e9 / ns2);
    }
}
