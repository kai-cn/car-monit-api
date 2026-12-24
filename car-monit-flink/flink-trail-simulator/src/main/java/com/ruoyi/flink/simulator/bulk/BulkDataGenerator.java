/*
 * @description 千万级仿真数据生成器。按现有 ODS 表结构批量生成「时空自洽」的流水：
 *              每张表的数据都来自同一批行程计划，因此门架抓拍与卡口交易可以互相印证，
 *              轨迹表也能据此还原出完整路线。写入走 COPY，单表千万级可在分钟级完成。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-simulator.jar --mode=bulk --rows=10000000 --days=90
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.CopyRowWriter;
import com.ruoyi.flink.common.jdbc.PipelinedCopyTarget;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.common.jdbc.TableSchema;
import com.ruoyi.flink.common.model.EnterExitInfo;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.model.TrailTypePolicy;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Hashing;
import com.ruoyi.flink.simulator.gen.EventFactory;
import com.ruoyi.flink.simulator.gen.SimEvent;
import com.ruoyi.flink.simulator.gen.TripPlan;
import com.ruoyi.flink.simulator.gen.TripPlanner;
import com.ruoyi.flink.simulator.gen.TripPoint;
import com.ruoyi.flink.simulator.gen.VehicleProfile;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.lang.management.ManagementFactory;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 批量历史数据生成器。
 */
public class BulkDataGenerator {

    private static final Logger LOG = LoggerFactory.getLogger(BulkDataGenerator.class);

    /** 路网是江西（36），与作业默认 --trail.type.home-province 保持一致。 */
    private static final String HOME_PROVINCE = "36";

    static final Map<StateType, String> PRIMARY_KEYS = new EnumMap<StateType, String>(StateType.class);

    static {
        PRIMARY_KEYS.put(StateType.GANTRY_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.PROV_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.STATION_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_RECORD, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_STATION_ENTER, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_STATION_EXIT, "big_id");
        PRIMARY_KEYS.put(StateType.BORDER_WEIGHING, "datauuid");
        PRIMARY_KEYS.put(StateType.SERVICE_AREA_CAPTURE, "big_id");
    }

    /** 表名别名：命令行里用短名，避免每次敲 40 个字符的表名。 */
    private static final java.util.Map<String, String> TABLE_ALIASES = new java.util.HashMap<String, String>();

    static {
        TABLE_ALIASES.put("gantry", "ods_rt_szdn_snapshot_flow_addcode");
        TABLE_ALIASES.put("fee", "ods_lwzxsfsj_fee_records_01");
        TABLE_ALIASES.put("trail", "zdata_trail_fitting");
        TABLE_ALIASES.put("prov", "ods_rt_szdn_snapshot_flow_provcapture_addcode");
        TABLE_ALIASES.put("station", "ods_rt_szdn_snapshot_flow_stationcapture_addcode");
        TABLE_ALIASES.put("enter", "ods_lwzxsfsj_fee_station_enter_01");
        TABLE_ALIASES.put("exit", "ods_lwzxsfsj_fee_station_exit_01");
        TABLE_ALIASES.put("weight", "ods_szdn_province_border_vehicle_weight_newstructure");
        TABLE_ALIASES.put("service", "ods_cxzt_fwqclls");
    }

    /**
     * 解析 {@code --table-rows} 参数，格式 {@code gantry=200000000,trail=10000000}。
     * 键可以是别名（见 {@link #TABLE_ALIASES}）或完整表名。
     */
    public static java.util.Map<String, Long> parseTableTargets(String spec) {
        java.util.Map<String, Long> result = new java.util.LinkedHashMap<String, Long>();
        if (spec == null || spec.trim().isEmpty()) {
            return result;
        }
        for (String part : spec.split(",")) {
            String item = part.trim();
            if (item.isEmpty()) {
                continue;
            }
            int eq = item.indexOf('=');
            if (eq <= 0) {
                throw new IllegalArgumentException("--table-rows 格式应为 表名=行数: " + item);
            }
            String key = item.substring(0, eq).trim();
            String table = TABLE_ALIASES.containsKey(key) ? TABLE_ALIASES.get(key) : key;
            long rows;
            try {
                rows = Long.parseLong(item.substring(eq + 1).trim());
            } catch (NumberFormatException e) {
                throw new IllegalArgumentException("--table-rows 行数不是数字: " + item, e);
            }
            if (rows <= 0) {
                throw new IllegalArgumentException("--table-rows 行数必须为正: " + item);
            }
            result.put(table, rows);
        }
        return result;
    }

    /** 核心表：由行程直接产生，产量高，作为主循环的停止条件。 */
    private static final StateType[] CORE_TYPES = {
            StateType.GANTRY_CAPTURE, StateType.FEE_RECORD,
            StateType.FEE_STATION_ENTER, StateType.FEE_STATION_EXIT};

    /** 稀疏表：单行程命中率低（服务区约 0.2 行/行程），按行补数，避免主循环为凑数空转。 */
    private static final StateType[] SPARSE_TYPES = {
            StateType.SERVICE_AREA_CAPTURE, StateType.BORDER_WEIGHING,
            StateType.PROV_CAPTURE, StateType.STATION_CAPTURE};

    private final String jdbcUrl;
    private final String user;
    private final String password;
    private final String schema;
    private final long seed;
    private final int days;
    private final boolean seedTrails;
    private final boolean bulkIndexMode;
    private final boolean resume;
    /**
     * 车辆池大小。真实高速上同一块车牌一年会跑十几到上百趟，若每趟随机新车牌，
     * 数据集里「一块车牌只有一条轨迹」，按车牌查询的选择性会比真实值乐观一个数量级。
     * 默认 20 万：1000 万行程 / 20 万车 ≈ 50 趟/车/90 天（≈0.55 趟/天），与路网规模相称。
     */
    private final int vehiclePoolSize;

    /**
     * 按表覆盖目标行数（表名 → 行数）。为空时所有表都用 {@code rowsPerTable}。
     *
     * <p>真实数据的表间比例并不相等：一次行程约产生 20 条门架流水、1 条轨迹、1 条入口、1 条出口。
     * 九张表都造 1000 万会让门架表只覆盖约 50 万个行程，按车牌查询的选择性被高估约 20 倍。
     * 用 {@code --table-rows=gantry=200000000,trail=10000000} 可以按真实比例造。
     */
    private final java.util.Map<String, Long> tableTargets;

    /** 每写入 N 行提交一次（0 表示整趟一个事务）。用于在磁盘受限环境约束 WAL 峰值。 */
    private long commitRows;

    /** 只生成不写库：用于分离「客户端生成成本」与「COPY/数据库成本」。 */
    private boolean dryRun;

    /** 列存压缩算法（none/lz4/zstd/pglz）；null 或空表示沿用库默认。 */
    private String columnarCompression = null;

    /** Citus columnar 的 stripe 行数上限；null 表示沿用库默认（150000）。 */
    private Integer columnarStripeRowLimit = null;

    /** Citus columnar 的 chunk group 行数上限；null 表示沿用库默认（10000）。 */
    private Integer columnarChunkGroupRowLimit = null;

    /** 跳过造数后的 ANALYZE（基准测试用；ANALYZE 大 text[] 表可能耗时数十秒）。 */
    private boolean skipAnalyze = false;

    /**
     * COPY 协议：{@code text}（默认）或 {@code binary}。
     *
     * <p>binary 省掉「客户端数值/时间格式化 + 服务端文本解析」两侧成本，
     * 在 4 核 cgroup 下客户端与服务端争抢同一份 CPU 时收益最明显。</p>
     */
    private String copyFormat = "text";

    /**
     * 批量数据的时间右边界。不能直接取 {@code Instant.now()}：行程从入口到出口可能跨数小时，
     * 若入口时间落在 now 附近，出口/门架时间会超过 now，质量校验会报「未来时间戳」。
     * 统一内收 12 小时（覆盖本路网最长行程 + 服务区停留），保证所有业务时间 <= 当前时刻。
     */
    private Instant dataEnd;

    /** 省界/非省界门架列表：稀疏表补数每行都要用，不能每行扫 402 个门架并新建 ArrayList。 */
    private List<RoadNetwork.Gantry> borderGantries = java.util.Collections.emptyList();
    private List<RoadNetwork.Gantry> nonBorderGantries = java.util.Collections.emptyList();

    public BulkDataGenerator(String jdbcUrl, String user, String password, String schema,
                             long seed, int days, boolean seedTrails) {
        this(jdbcUrl, user, password, schema, seed, days, seedTrails, false, false, 200000, null);
    }

    public BulkDataGenerator(String jdbcUrl, String user, String password, String schema,
                             long seed, int days, boolean seedTrails, boolean bulkIndexMode) {
        this(jdbcUrl, user, password, schema, seed, days, seedTrails, bulkIndexMode, false, 200000, null);
    }

    public BulkDataGenerator(String jdbcUrl, String user, String password, String schema,
                             long seed, int days, boolean seedTrails, boolean bulkIndexMode, boolean resume) {
        this(jdbcUrl, user, password, schema, seed, days, seedTrails, bulkIndexMode, resume, 200000, null);
    }

    public BulkDataGenerator(String jdbcUrl, String user, String password, String schema,
                             long seed, int days, boolean seedTrails, boolean bulkIndexMode, boolean resume,
                             int vehiclePoolSize) {
        this(jdbcUrl, user, password, schema, seed, days, seedTrails, bulkIndexMode, resume,
                vehiclePoolSize, null);
    }

    public BulkDataGenerator(String jdbcUrl, String user, String password, String schema,
                             long seed, int days, boolean seedTrails, boolean bulkIndexMode, boolean resume,
                             int vehiclePoolSize, java.util.Map<String, Long> tableTargets) {
        this.jdbcUrl = jdbcUrl;
        this.user = user;
        this.password = password;
        this.schema = schema;
        this.seed = seed;
        this.days = days;
        this.seedTrails = seedTrails;
        this.bulkIndexMode = bulkIndexMode;
        this.resume = resume;
        this.vehiclePoolSize = Math.max(1000, vehiclePoolSize);
        this.tableTargets = tableTargets == null
                ? java.util.Collections.<String, Long>emptyMap() : tableTargets;
    }

    /**
     * 每 N 行提交一次 COPY。0 表示保持旧行为（一个 worker 的一张表一个长事务）。
     * 磁盘受限时建议 20 万~50 万：WAL 可被 checkpoint 回收，进程被杀也只丢最后一段。
     */
    public void setCommitRows(long commitRows) {
        this.commitRows = Math.max(0L, commitRows);
    }

    public void setDryRun(boolean dryRun) {
        this.dryRun = dryRun;
    }

    /**
     * 设置分批提交与列存压缩参数。
     *
     * <p>列存压缩算法只影响「新建列存表」时的默认值：Citus columnar 的
     * {@code columnar.compression} 是建表时固化的选项，对已存在的表改 GUC 无效
     * （实测四组不同 GUC 写同一张表，行宽完全一致，均为 61.5 B）。</p>
     *
     * @param commitRows          每多少行提交一次事务；{@code <=0} 表示不分批
     * @param columnarCompression 列存压缩算法，{@code null} 表示沿用库默认
     * @return this，便于链式调用
     */
    public BulkDataGenerator withBatchOptions(long commitRows, String columnarCompression) {
        this.commitRows = Math.max(0L, commitRows);
        this.columnarCompression = columnarCompression;
        return this;
    }

    /**
     * 设置 Citus columnar 的 stripe / chunk group 行数上限。
     *
     * <p>stripe 是列存写缓冲的基本单位；默认 150000 行。并发写多张表时，
     * 内存峰值近似 {@code 并发数 × stripe_rows × 列数 × 每列缓冲}，
     * 8 GiB 沙箱下适当调小可避免 OOM，但过小会增加 stripe 数、降低压缩率。
     * 传 {@code null} 表示沿用库默认。</p>
     */
    public BulkDataGenerator withColumnarTuning(Integer stripeRowLimit, Integer chunkGroupRowLimit) {
        this.columnarStripeRowLimit = stripeRowLimit;
        this.columnarChunkGroupRowLimit = chunkGroupRowLimit;
        return this;
    }

    /** 跳过造数后的 ANALYZE，基准测试专用。 */
    public BulkDataGenerator withSkipAnalyze(boolean skip) {
        this.skipAnalyze = skip;
        return this;
    }

    /**
     * 设置 COPY 协议。
     *
     * @param format {@code text} 或 {@code binary}；其它值按 text 处理并告警
     */
    public BulkDataGenerator withCopyFormat(String format) {
        String normalized = format == null ? "text" : format.trim().toLowerCase(java.util.Locale.ROOT);
        if (!"text".equals(normalized) && !"binary".equals(normalized)) {
            LOG.warn("未知 copy-format={}，回退 text", format);
            normalized = "text";
        }
        this.copyFormat = normalized;
        return this;
    }

    /** 当前是否使用 binary COPY。 */
    private boolean binaryCopy() {
        return "binary".equals(copyFormat);
    }

    /** 是否使用 COPY ... FREEZE（要求表在当前事务内被 TRUNCATE）。 */
    private boolean freezeCopy = false;

    /** FREEZE 并行模式：每表一条写线程，多 worker 只做编码。 */
    private boolean pipelined = false;

    /**
     * 是否允许 FREEZE 走流水线（默认关闭）。
     *
     * <p>实测（PG19，4 核/8 GiB，300 万门架 + 8 表各 20 万）流水线版 147k~185k 行/s，
     * 反而不如单线程直写 213k~216k：一张表的 COPY 流只由一个后端进程处理（单核），
     * 客户端并不是瓶颈，把编码拆到多线程只是多了一次块交接与线程切换。
     * 该能力保留给「分区表并行装载」——那时每分区各有一条流，多 producer 才有意义。</p>
     */
    private boolean freezePipeline = false;

    /** 流水线模式下每张表的写通道（表名 → 通道）。 */
    private final Map<String, PipelinedCopyTarget> pipelines =
            new LinkedHashMap<String, PipelinedCopyTarget>();

    /**
     * 启用 COPY FREEZE。
     *
     * <p>FREEZE 跳过 WAL 与提交后的 hint-bit 写入，但 PostgreSQL 要求目标表
     * 「在当前事务内被创建或 TRUNCATE」。因此本模式会在每张表的写事务里先 TRUNCATE，
     * 且必须 {@code commitRows=0}（整表单事务）。</p>
     *
     * <p>{@code threads>1} 时自动切到流水线模式：TRUNCATE 与 COPY 流仍由每表一条写线程独占，
     * 多个 worker 并行编码后按块投喂，既守住 FREEZE 的单写者前提，又不再把编码压在一个核上。</p>
     */
    public BulkDataGenerator withFreeze(boolean freeze) {
        this.freezeCopy = freeze;
        return this;
    }

    /**
     * 允许 {@code --freeze} 配合 {@code threads>1}：每表一条写线程 + 多 producer 编码。
     *
     * <p>默认关闭。非分区表上实测无收益（见字段注释），关闭时 {@code freeze+threads>1}
     * 仍直接报错，避免多个 worker 各自 TRUNCATE 同一张表把数据清空。</p>
     */
    public BulkDataGenerator withFreezePipeline(boolean enabled) {
        this.freezePipeline = enabled;
        return this;
    }

    /**
     * 固定数据时间右边界。
     *
     * <p>默认取 {@code Instant.now() - 12h}，每次运行都不同，导致同 seed 也造不出同一份数据，
     * A/B 与「text vs binary 一致性」校验都无法逐行比对。基准测试应显式固定该值。</p>
     */
    public BulkDataGenerator withDataEnd(Instant end) {
        this.dataEnd = end;
        return this;
    }

    /** 只生成不写库，基准测试专用。 */
    public BulkDataGenerator withDryRun(boolean dry) {
        this.dryRun = dry;
        return this;
    }

    /**
     * 构造固定车辆池：车牌唯一，车型/轴数/载重固定。
     *
     * <p>同一块车牌在数据集中会重复出现多次行程，这才是「一辆车跑很多趟」的真实形态；
     * 也保证了跨表关联（门架/收费/入口/出口/轨迹）落在同一辆车上。
     */
    static VehicleProfile[] buildVehiclePool(Random random, int size) {
        VehicleProfile[] pool = new VehicleProfile[size];
        java.util.Set<String> plates = new java.util.HashSet<String>(size * 2);
        int i = 0;
        int guard = 0;
        while (i < size && guard < size * 20) {
            guard++;
            VehicleProfile vehicle = VehicleProfile.random(random);
            if (plates.add(vehicle.getPlateNumber())) {
                pool[i++] = vehicle;
            }
        }
        if (i < size) {
            // 极端情况下（车牌空间不足）缩短池子，但不能留 null 导致后续 NPE
            VehicleProfile[] shorter = new VehicleProfile[i];
            System.arraycopy(pool, 0, shorter, 0, i);
            LOG.warn("车辆池仅生成 {} 辆（目标 {}），请检查车牌生成空间", i, size);
            return shorter;
        }
        LOG.info("车辆池就绪：{} 辆（车牌唯一）", size);
        return pool;
    }

    /**
     * 生成数据。
     *
     * @param rowsPerTable 每张 ODS 表目标行数
     * @param network      路网
     * @return 实际写入行数（按表）
     */
    public Map<String, Long> generate(long rowsPerTable, RoadNetwork network) throws Exception {
        return generate(rowsPerTable, network, 1);
    }

    /**
     * 生成数据。
     *
     * @param rowsPerTable 每张表目标行数
     * @param network      路网
     * @param threads      并行度。每个线程独立连接、独立 COPY 流；
     *                     PostgreSQL 允许不同连接并发 COPY 同一张表，主键由全局原子序列保证唯一
     * @return 实际写入行数（按表）
     */
    public Map<String, Long> generate(long rowsPerTable, RoadNetwork network, int threads) throws Exception {
        try {
            Class.forName("org.postgresql.Driver");
        } catch (ClassNotFoundException e) {
            throw new IllegalStateException("缺少 PostgreSQL 驱动", e);
        }
        Map<String, AtomicLong> counters = new LinkedHashMap<String, AtomicLong>();
        List<String> tables = new ArrayList<String>();
        for (StateType type : PRIMARY_KEYS.keySet()) {
            tables.add(type.table());
            counters.put(type.table(), new AtomicLong());
        }
        if (seedTrails) {
            tables.add("zdata_trail_fitting");
            counters.put("zdata_trail_fitting", new AtomicLong());
        }
        // 每张表的目标行数：默认 rowsPerTable，可用 tableTargets 按真实比例覆盖
        Map<String, Long> targets = new LinkedHashMap<String, Long>();
        for (String table : tables) {
            targets.put(table, targetOf(table, rowsPerTable));
        }
        if (!tableTargets.isEmpty()) {
            LOG.info("按表目标行数覆盖: {}", tableTargets);
        }

        if (resume) {
            try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
                for (String table : tables) {
                    long existing = countRows(conn, table);
                    counters.get(table).set(Math.min(existing, targets.get(table)));
                    LOG.info("断点续跑：{} 已有 {} 行", table, existing);
                }
            }
        }
        long begin = System.currentTimeMillis();
        int workers = Math.max(1, Math.min(threads, 16));
        // 车辆池只建一次：每个线程各建 20 万辆车会把堆占满（8×200k 对象），
        // 实测会让吞吐从 2.7k 行/s 掉到 0.9k 行/s，全花在 GC 上。
        VehicleProfile[] vehiclePool = buildVehiclePool(new Random(seed), vehiclePoolSize);
        List<RoadNetwork.Gantry> borders = new ArrayList<RoadNetwork.Gantry>();
        List<RoadNetwork.Gantry> nonBorders = new ArrayList<RoadNetwork.Gantry>();
        for (RoadNetwork.Gantry gantry : network.getGantries()) {
            if (gantry.isBorder()) {
                borders.add(gantry);
            } else {
                nonBorders.add(gantry);
            }
        }
        this.borderGantries = borders;
        this.nonBorderGantries = nonBorders;
        LOG.info("稀疏表门架索引就绪：省界 {} / 非省界 {}", borders.size(), nonBorders.size());
        if (freezeCopy && (commitRows > 0 || dryRun)) {
            throw new IllegalArgumentException("--freeze 只能配合单事务（commit-rows=0）使用："
                    + "FREEZE 要求表在当前事务内被 TRUNCATE，分批提交会破坏该前提");
        }
        Instant rangeEnd = this.dataEnd == null
                ? Instant.now().minusSeconds(12 * 3600L) : this.dataEnd;
        this.dataEnd = rangeEnd;
        Instant rangeStart = rangeEnd.minusSeconds(days * 86400L);
        if (seedTrails && !dryRun) {
            try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
                PartitionMaintenance.ensureAround(conn, rangeStart, rangeEnd);
            }
        }
        if (bulkIndexMode && !dryRun) {
            try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
                IndexMaintenance.dropSecondaryIndexes(conn, schema, tables);
            }
        }
        // 流水线必须在分区维护与删索引之后建立：它一开事务就 TRUNCATE 并持有
        // AccessExclusiveLock 到装载结束，先建会把后续的 DROP INDEX / 分区 DDL 锁死。
        // FREEZE 的单写者限制也由它消解：一张表仍只有一个写事务（TRUNCATE 一次），
        // 但编码由多个 worker 并行完成后经块队列投喂给该表的写线程。
        if (freezeCopy && workers > 1) {
            if (!freezePipeline) {
                throw new IllegalArgumentException("--freeze 只能单线程运行（threads=1）："
                        + "多 worker 会各自 TRUNCATE 同一张表，导致数据互相覆盖或锁等待；"
                        + "确需并行请加 --freeze-pipeline=true（每表单写线程，实测非分区表无收益）");
            }
            openPipelines(workers);
        }
        ExecutorService pool = Executors.newFixedThreadPool(workers);
        List<Future<?>> futures = new ArrayList<Future<?>>();
        try {
            for (int i = 0; i < workers; i++) {
                final long workerSeed = seed + i * 7919L;
                futures.add(pool.submit(() -> {
                    try {
                        runWorker(workerSeed, network, targets, counters, vehiclePool);
                    } catch (Exception e) {
                        throw new IllegalStateException("造数线程失败", e);
                    }
                    return null;
                }));
            }
            pool.shutdown();
            for (Future<?> future : futures) {
                future.get();
            }

            // 稀疏表按行补数：保证「每张流水表都达到目标行数」，同时不破坏核心表的行程自洽性。
            // 主循环结束后 CPU 已空闲，这里用满线程数——服务区/称重表按行程比例只有 0.2~0.7 行/行程，
            // 若仍按行程凑数，千万级需要数千万行程（实测 4 线程要跑 5 小时）。
            fillSparseTables(network, targets, counters, workers);
            // 流水线模式：所有 producer 已关闭，这里排空块队列、写 EOF 并逐表提交。
            finishPipelines();
        } catch (Exception e) {
            pool.shutdownNow();
            abortPipelines();
            throw e;
        }
        long writeEnd = System.currentTimeMillis();
        double writeSeconds = Math.max(1L, writeEnd - begin) / 1000D;
        long writtenRows = 0L;
        for (AtomicLong value : counters.values()) {
            writtenRows += value.get();
        }
        LOG.info("数据写入完成: 总行数={}, 写入耗时={}s, 写入吞吐={} 行/s（不含索引重建/ANALYZE）",
                writtenRows, String.format("%.1f", writeSeconds),
                String.format("%.0f", writtenRows / writeSeconds));
        if (bulkIndexMode && !dryRun) {
            try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
                IndexMaintenance.recreateFromScript(conn, IndexMaintenance.resolveIndexScript());
            }
        }
        if (!dryRun && !skipAnalyze) {
            analyzeTables(tables);
        }

        Map<String, Long> written = new LinkedHashMap<String, Long>();
        for (String table : tables) {
            written.put(table, counters.get(table).get());
        }
        double seconds = Math.max(1L, System.currentTimeMillis() - begin) / 1000D;
        long total = 0L;
        for (Long value : written.values()) {
            total += value;
        }
        LOG.info("批量生成完成: 并行度={}, 总行数={}, 耗时={}s, 吞吐={} 行/s",
                workers, total, String.format("%.1f", seconds), String.format("%.0f", total / seconds));
        // 客户端 CPU 占用：区分「客户端编码打满」与「在等服务端」是判断能否继续加并行的前提。
        // 4 核配额下平均 >3.5 核说明瓶颈在客户端；<2 核说明在等 PG 或等锁。
        java.lang.management.OperatingSystemMXBean os = ManagementFactory.getOperatingSystemMXBean();
        if (os instanceof com.sun.management.OperatingSystemMXBean) {
            double cpuSeconds = ((com.sun.management.OperatingSystemMXBean) os).getProcessCpuTime() / 1e9;
            LOG.info("客户端 CPU: {}s（平均 {} 核 / 配额 4 核）",
                    String.format("%.1f", cpuSeconds), String.format("%.2f", cpuSeconds / seconds));
        }
        LOG.info("各表行数: {}", written);
        return written;
    }

    /**
     * 建立「每表一条写线程」的 COPY 流水线（仅 FREEZE 且并行度 &gt; 1 时使用）。
     *
     * <p>表连接在本方法内一次性打开并各自 TRUNCATE：TRUNCATE 拿的是 AccessExclusiveLock，
     * 一直持有到装载结束提交，因此期间该表不能被其他会话访问——造数场景可接受，
     * 但必须保证此时没有 Flink 作业在写同一张表。</p>
     */
    private void openPipelines(int workers) throws Exception {
        int queueDepth = Math.max(8, workers * 4);
        int poolSize = workers * 2 + 2;
        try (Connection meta = DriverManager.getConnection(jdbcUrl, user, password)) {
            for (StateType type : PRIMARY_KEYS.keySet()) {
                TableSchema tableSchema = TableSchema.load(meta, schema, type.table(), PRIMARY_KEYS.get(type));
                pipelines.put(type.table(), newPipeline(tableSchema, queueDepth, poolSize));
            }
            if (seedTrails) {
                TableSchema trailSchema = TableSchema.load(meta, schema, "zdata_trail_fitting", "cid");
                pipelines.put("zdata_trail_fitting", newPipeline(trailSchema, queueDepth, poolSize));
            }
        } catch (Exception e) {
            abortPipelines();
            throw e;
        }
        pipelined = true;
        LOG.info("FREEZE 流水线模式：{} 张表各 1 条写线程，{} 个 worker 并行编码（队列 {} 块/表）",
                pipelines.size(), workers, queueDepth);
    }

    private PipelinedCopyTarget newPipeline(TableSchema tableSchema, int queueDepth, int poolSize)
            throws Exception {
        Connection conn = DriverManager.getConnection(jdbcUrl, user, password);
        try {
            tuneForBulkLoad(conn);
            return new PipelinedCopyTarget(conn, tableSchema, binaryCopy(), true, queueDepth, poolSize);
        } catch (Exception e) {
            conn.close();
            throw e;
        }
    }

    /** 排空各表块队列、写 EOF 并逐表提交；任一表失败即回滚其余表。 */
    private void finishPipelines() throws Exception {
        if (!pipelined) {
            return;
        }
        Exception failure = null;
        for (PipelinedCopyTarget target : pipelines.values()) {
            try {
                target.finish();
            } catch (Exception e) {
                if (failure == null) {
                    failure = e;
                }
            }
        }
        pipelined = false;
        if (failure != null) {
            abortPipelines();
            throw failure;
        }
    }

    private void abortPipelines() {
        for (PipelinedCopyTarget target : pipelines.values()) {
            try {
                target.abort();
            } catch (Exception e) {
                LOG.warn("回滚流水线失败: {}", target.getTable(), e);
            }
        }
        pipelines.clear();
        pipelined = false;
    }

    /**
     * 单表写入通道：一条独立连接 + 一条常驻 COPY 流。
     *
     * <p>为什么必须「一表一连接」：PostgreSQL 的扩展查询协议在同一连接上**不允许并发 COPY**，
     * 若 9 张表共用一条连接，切换表时驱动会阻塞在 {@code QueryExecutorImpl.waitOnLock}
     * （实测直接死锁，4 个 worker 全部停在 {@code CopyManager.copyIn}）。</p>
     */
    private interface RowTarget extends AutoCloseable {

        void write(Payload payload) throws Exception;

        /** 轨迹行由 TrailRowBuilder 直接写 COPY 缓冲。 */
        boolean writeTrail(TrailRowBuilder builder, TripPlan plan) throws Exception;

        @Override
        void close() throws Exception;
    }

    private final class TableChannel implements RowTarget {

        private final Connection connection;
        private CopyRowWriter writer;

        private TableChannel(TableSchema schema) throws Exception {
            this(schema, false);
        }

        private TableChannel(TableSchema schema, boolean discard) throws Exception {
            if (discard) {
                this.connection = null;
                this.writer = new CopyRowWriter(schema, binaryCopy());
                return;
            }
            this.connection = DriverManager.getConnection(jdbcUrl, user, password);
            this.connection.setAutoCommit(false);
            tuneForBulkLoad(this.connection);
            if (freezeCopy) {
                // FREEZE 的硬前提：表在本事务内被 TRUNCATE。放在 COPY 之前、同一事务内。
                try (java.sql.Statement st = this.connection.createStatement()) {
                    st.execute("TRUNCATE TABLE " + schema.getSchema() + "." + schema.getTable());
                }
            }
            // 分批提交下沉到 CopyRowWriter：同一条连接、同一条 COPY 语句重开流，
            // 避免「关流 + 重建 writer 对象」在每批次边界多付一次驱动侧对象构造。
            this.writer = new CopyRowWriter(this.connection, schema, commitRows, binaryCopy(), freezeCopy);
        }

        @Override
        public void write(Payload payload) throws Exception {
            writer.write(payload);
        }

        /** 轨迹行由 TrailRowBuilder 直接写 COPY 缓冲；分批提交同样由 writer 内部完成。 */
        public boolean writeTrail(TrailRowBuilder builder, TripPlan plan) throws Exception {
            return builder.writeTo(writer, plan);
        }

        @Override
        public void close() throws Exception {
            try {
                writer.close();
                if (connection != null) {
                    connection.commit();
                }
            } finally {
                if (connection != null) {
                    connection.close();
                }
            }
        }
    }

    /**
     * 流水线通道：producer 侧只编码，不碰连接。
     *
     * <p>用于 {@code --freeze} 且并行度 &gt; 1 的场景：写事务与 COPY 流由
     * {@link PipelinedCopyTarget} 独占一条线程，多个 worker 通过块队列并发投喂，
     * 从而既满足 FREEZE「表单事务 + 单写者」的前提，又不再把编码压在一个核上。</p>
     */
    private final class PipelinedChannel implements RowTarget {

        private final PipelinedCopyTarget.Producer producer;

        private PipelinedChannel(PipelinedCopyTarget target) {
            this.producer = target.newProducer();
        }

        @Override
        public void write(Payload payload) throws Exception {
            producer.writer().write(payload);
        }

        @Override
        public boolean writeTrail(TrailRowBuilder builder, TripPlan plan) throws Exception {
            return builder.writeTo(producer.writer(), plan);
        }

        @Override
        public void close() throws Exception {
            producer.close();
        }
    }

    /** 按当前模式打开一张表的写入通道：流水线模式不建连接，直连模式一表一连接。 */
    private RowTarget openChannel(String table, TableSchema schema) throws Exception {
        if (pipelined) {
            PipelinedCopyTarget target = pipelines.get(table);
            if (target == null) {
                throw new IllegalStateException("流水线缺少表 " + table);
            }
            return new PipelinedChannel(target);
        }
        return new TableChannel(schema, dryRun);
    }

    private void runWorker(long workerSeed, RoadNetwork network, Map<String, Long> targets,
                           Map<String, AtomicLong> counters, VehicleProfile[] vehiclePool) throws Exception {
        Map<StateType, TableSchema> schemas = new LinkedHashMap<StateType, TableSchema>();
        TableSchema trailSchema = null;
        try (Connection meta = DriverManager.getConnection(jdbcUrl, user, password)) {
            for (StateType type : PRIMARY_KEYS.keySet()) {
                schemas.put(type, TableSchema.load(meta, schema, type.table(), PRIMARY_KEYS.get(type)));
            }
            if (seedTrails) {
                trailSchema = TableSchema.load(meta, schema, "zdata_trail_fitting", "cid");
            }
        }

        Map<StateType, RowTarget> channels = new EnumMap<StateType, RowTarget>(StateType.class);
        final RowTarget[] trailChannel = new RowTarget[1];
        TrailRowBuilder trailRowBuilder = seedTrails ? new TrailRowBuilder(trailSchema) : null;

        Random random = new Random(workerSeed);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Instant end = dataEnd == null ? Instant.now().minusSeconds(12 * 3600L) : dataEnd;
        Instant start = end.minusSeconds(days * 86400L);

        EventFactory.EventSink sink = (type, payload) -> {
            AtomicLong counter = counters.get(type.table());
            if (counter == null) {
                return;
            }
            if (!reserve(counter, targetOf(targets, type.table()))) {
                return;
            }
            RowTarget channel = channels.get(type);
            if (channel == null) {
                channel = openChannel(type.table(), schemas.get(type));
                channels.put(type, channel);
            }
            channel.write(payload);
        };

        try {
            long trips = 0;
            while (!coreReached(counters, targets)) {
                // 只构造尚未达标的来源：门架/卡口通常先满，继续构造只会浪费 CPU
                java.util.EnumSet<StateType> needed = java.util.EnumSet.noneOf(StateType.class);
                for (StateType type : StateType.values()) {
                    AtomicLong counter = counters.get(type.table());
                    if (counter != null && counter.get() < targetOf(targets, type.table())) {
                        needed.add(type);
                    }
                }
                boolean needTrail = seedTrails
                        && counters.get("zdata_trail_fitting").get() < targets.get("zdata_trail_fitting");
                if (needed.isEmpty() && !needTrail) {
                    break;
                }
                Instant entryTime = start.plusSeconds((long) (random.nextDouble() * days * 86400L));
                VehicleProfile vehicle = vehiclePool[random.nextInt(vehiclePool.length)];
                TripPlan plan = planner.plan(random, entryTime, vehicle);
                if (plan == null) {
                    continue;
                }
                factory.buildStream(plan, random, end, needed, sink);
                if (needTrail && reserve(counters.get("zdata_trail_fitting"),
                        targets.get("zdata_trail_fitting"))) {
                    if (trailChannel[0] == null) {
                        trailChannel[0] = openChannel("zdata_trail_fitting", trailSchema);
                    }
                    if (!trailChannel[0].writeTrail(trailRowBuilder, plan)) {
                        // 点数不足的行程不产轨迹行，释放已占用的名额，保证最终行数精确
                        counters.get("zdata_trail_fitting").decrementAndGet();
                    }
                }
                trips++;
                if (trips % 20000 == 0) {
                    LOG.info("worker {} 已生成 {} 个行程", workerSeed, trips);
                }
            }
        } finally {
            Exception failure = null;
            List<RowTarget> all = new ArrayList<RowTarget>(channels.values());
            if (trailChannel[0] != null) {
                all.add(trailChannel[0]);
            }
            for (RowTarget channel : all) {
                try {
                    channel.close();
                } catch (Exception e) {
                    if (failure == null) {
                        failure = e;
                    }
                }
            }
            if (failure != null) {
                throw failure;
            }
        }
    }

    /**
     * 轨迹表行构造器：把一次行程的点集编码成 {@code zdata_trail_fitting} 的一行。
     *
     * <p>与旧实现的区别：点对象与列表按 worker 复用（千万级轨迹下可省 2 亿次短命对象分配），
     * trailpoints 数组直接写进 COPY 缓冲（不再先拼一个几十 KB 的中间 String）。</p>
     */
    private final class TrailRowBuilder {

        /** 列顺序固定校验：DDL 漂移时立即失败，而不是把 JSON 写进错误的列。 */
        private final int trailPointsIndex;

        private final List<TrailPoint> points = new ArrayList<TrailPoint>();
        private TrailPoint[] pool = new TrailPoint[0];

        private TrailRowBuilder(TableSchema trailSchema) {
            List<TableSchema.Column> columns = trailSchema.getColumns();
            int index = -1;
            for (int i = 0; i < columns.size(); i++) {
                if ("trailpoints".equalsIgnoreCase(columns.get(i).getName())) {
                    index = i;
                }
            }
            if (index < 0) {
                throw new IllegalStateException("zdata_trail_fitting 缺少 trailpoints 列");
            }
            this.trailPointsIndex = index;
        }

        private TrailPoint pointAt(int index) {
            if (index >= pool.length) {
                TrailPoint[] grown = new TrailPoint[Math.max(16, index + 8)];
                System.arraycopy(pool, 0, grown, 0, pool.length);
                pool = grown;
            }
            TrailPoint point = pool[index];
            if (point == null) {
                point = new TrailPoint();
                pool[index] = point;
            }
            return point;
        }

        /**
         * 写一行。
         *
         * @return false 表示点数不足（调用方需要回退已占用的行数名额）
         */
        private boolean writeTo(CopyRowWriter writer, TripPlan plan) throws Exception {
            points.clear();
            int used = 0;
            for (int i = 0; i < plan.getPoints().size(); i++) {
                com.ruoyi.flink.simulator.gen.TripPoint point = plan.getPoints().get(i);
                if (!point.isCaptured()
                        && point.getKind() != com.ruoyi.flink.simulator.gen.TripPoint.Kind.TOLL_ENTRY
                        && point.getKind() != com.ruoyi.flink.simulator.gen.TripPoint.Kind.TOLL_EXIT) {
                    continue;
                }
                TrailPoint tp = pointAt(used++);
                fill(tp, plan, point);
                points.add(tp);
            }
            if (points.size() < 2) {
                return false;
            }
            // 行程点集本就按时间递增；仅在乱序时排序，避免每行一次 O(n log n)
            boolean sorted = true;
            for (int i = 1; i < points.size(); i++) {
                if (TrailPointCodec.compare(points.get(i - 1), points.get(i)) > 0) {
                    sorted = false;
                    break;
                }
            }
            if (!sorted) {
                points.sort(TrailPointCodec::compare);
            }
            String firstUuid = points.get(0).getPointUuid();
            String cid = Hashing.trailCid(plan.getVehicle().getPlateCore(), firstUuid);

            writer.beginRow();
            writer.column(cid);
            writer.column(plan.getVehicle().getAxleCount());
            writer.column(plan.getEntryTime());
            writer.column("L1");
            writer.column(plan.getEntryToll().getCode());
            writer.column(plan.getEntryToll().getName());
            writer.column(plan.getVehicle().getVehicleClass());
            writer.column(plan.getVehicle().getPlateNumber());
            writer.column(plan.getVehicle().getVehicleTypeCode());
            writer.column(plan.getVehicle().getWeightKg());
            writer.column(plan.getExitTime());
            writer.column("L2");
            writer.column(plan.getExitToll().getCode());
            writer.column(plan.getExitToll().getName());
            writer.column(plan.getVehicle().getVehicleClass());
            writer.column(plan.getVehicle().getPlateNumber());
            writer.column(plan.getVehicle().getVehicleTypeCode());
            writer.column(plan.getVehicle().getWeightKg());
            writer.columnPgArray(TrailPointCodec.encodeAll(points));
            writer.column(trailTypeOf(plan));
            writer.endRow();
            return true;
        }

        private void fill(TrailPoint tp, TripPlan plan, com.ruoyi.flink.simulator.gen.TripPoint point) {
            tp.setCaptureTime(point.getTime());
            tp.setPlateNumber(plan.getVehicle().getPlateNumber());
            tp.setStateType(stateTypeOf(point));
            // 加入行程盐（进站毫秒）：只用车牌+时刻+类型时，同一辆车在同一天同一秒进入同一站的两个行程
            // 会生成相同 UUID → 相同 cid → 轨迹表出现重复主键（实测 1000 万行里 6 对）。
            tp.setPointUuid(Hashing.stableUuid(plan.getVehicle().getPlateCore()
                    + "|" + plan.getSalt()
                    + "|" + point.getTime().toEpochMilli() + "|" + point.getKind()));
            tp.setLocationCode(locationCodeOf(point));
            tp.setLocationId(locationIdOf(point));
            tp.setSectionCode(sectionOf(point));
            tp.setOrgCode(orgOf(point));
            tp.setPileNo(pileOf(point));
            tp.setLon(lonOf(point));
            tp.setLat(latOf(point));
            tp.setSpeed(point.getSpeedKmh() > 0 ? point.getSpeedKmh() : null);
        }
    }

    /** 批量导入会话调优：降低 WAL 刷盘频率，导入结束后由业务连接恢复默认。 */
    private void tuneForBulkLoad(Connection conn) throws Exception {
        java.util.Set<String> gucs = supportedGucs(conn);
        try (java.sql.Statement st = conn.createStatement()) {
            st.execute("SET synchronous_commit = off");
            st.execute("SET maintenance_work_mem = '512MB'");
            st.execute("SET statement_timeout = 0");
            // openGauss 没有 lock_timeout（对应参数叫 lockwait_timeout）。
            // 注意：不能"先试错再兜底"——连接此时已在事务中，失败的 SET 会把事务打成 aborted，
            // 后续 COPY 全部报 "current transaction is aborted"（BUG-26）。
            // 因此先查 pg_settings 判断参数是否存在，再决定发哪一条。
            setIfSupported(st, gucs, "lock_timeout", "0", "lockwait_timeout", "0");
            st.execute("SET application_name = 'bulk-gen'");
            // 列存压缩算法：zstd 压缩率高但 CPU 重，lz4 在本机实测写入快 2 倍以上，
            // 体积只多 30%。只在目标表确实是 columnar 时生效，行存表不受影响。
            // openGauss 的压缩是建表选项（WITH (COMPRESSION=...)），没有同名 GUC。
            if (columnarCompression != null && !columnarCompression.isEmpty()) {
                if (gucs.contains("columnar.compression")) {
                    st.execute("SET columnar.compression = '" + columnarCompression + "'");
                } else {
                    LOG.warn("目标库不支持 columnar.compression，忽略该参数"
                            + "（openGauss 请用建表选项 WITH (COMPRESSION=...)）");
                }
            }
            // Citus columnar 的 stripe/chunk 行数上限。默认 150000/10000；
            // 并发写多表时按内存预算调小，单表大装载可调大以减少 stripe 数。
            if (columnarStripeRowLimit != null && gucs.contains("columnar.stripe_row_limit")) {
                st.execute("SET columnar.stripe_row_limit = " + columnarStripeRowLimit);
            }
            if (columnarChunkGroupRowLimit != null && gucs.contains("columnar.chunk_group_row_limit")) {
                st.execute("SET columnar.chunk_group_row_limit = " + columnarChunkGroupRowLimit);
            }
            // openGauss 列存写回批量：默认每列 8 MB 触发一次回写。这里提到 32 MB / 4 MB 阈值，
            // 但 3 轮 A/B 实测收益在噪声内（96,899 vs 94,224 行/s，±5%），**未确认有效**；
            // 保留是因为对 2000 万行以上大批次可能有边际收益，见 docs/flink/20 §2.4。
            if (gucs.contains("cstore_backwrite_quantity")) {
                st.execute("SET cstore_backwrite_quantity = 32768");
                if (gucs.contains("cstore_backwrite_max_threshold")) {
                    st.execute("SET cstore_backwrite_max_threshold = 4194304");
                }
            }
        }
    }

    /** 每个 JDBC URL 只查一次 pg_settings，缓存支持的参数名集合。 */
    private static final java.util.Map<String, java.util.Set<String>> GUC_CACHE =
            new java.util.concurrent.ConcurrentHashMap<String, java.util.Set<String>>();

    private java.util.Set<String> supportedGucs(Connection conn) {
        String key;
        try {
            key = conn.getMetaData().getURL();
        } catch (java.sql.SQLException e) {
            key = "default";
        }
        java.util.Set<String> cached = GUC_CACHE.get(key);
        if (cached != null) {
            return cached;
        }
        java.util.Set<String> names = new java.util.HashSet<String>();
        try (java.sql.Statement st = conn.createStatement();
             java.sql.ResultSet rs = st.executeQuery("SELECT name FROM pg_settings")) {
            while (rs.next()) {
                names.add(rs.getString(1));
            }
        } catch (java.sql.SQLException e) {
            LOG.warn("读取 pg_settings 失败，按「全部参数可用」处理: {}", e.getMessage());
        }
        // citus_columnar 的 columnar.* 是扩展模块注册的 GUC：模块在本后端尚未加载时
        // 不出现在 pg_settings 里，但 SET 仍会作为 placeholder 被接受、并在模块加载时生效。
        // 只按 pg_settings 判断会把 --columnar-stripe-row-limit 静默丢弃（EV-11）。
        // 因此用 pg_am 判断列存能力，有列存访问方法就补上这三个参数名。
        try (java.sql.Statement st = conn.createStatement();
             java.sql.ResultSet rs = st.executeQuery(
                     "SELECT count(*) FROM pg_am WHERE amname = 'columnar'")) {
            if (rs.next() && rs.getInt(1) > 0) {
                names.add("columnar.compression");
                names.add("columnar.stripe_row_limit");
                names.add("columnar.chunk_group_row_limit");
            }
        } catch (java.sql.SQLException e) {
            LOG.warn("探测 columnar 访问方法失败，列存调优参数将不可用: {}", e.getMessage());
        }
        GUC_CACHE.put(key, names);
        return names;
    }

    /** 按候选名依次尝试，只发目标库确实存在的那个参数，避免事务被 abort。 */
    private void setIfSupported(java.sql.Statement st, java.util.Set<String> gucs,
                                String... nameValuePairs) throws java.sql.SQLException {
        for (int i = 0; i + 1 < nameValuePairs.length; i += 2) {
            if (gucs.isEmpty() || gucs.contains(nameValuePairs[i])) {
                st.execute("SET " + nameValuePairs[i] + " = " + nameValuePairs[i + 1]);
                return;
            }
        }
        LOG.debug("会话参数在目标库均不存在，已跳过: {}", java.util.Arrays.toString(nameValuePairs));
    }

    private boolean coreReached(Map<String, AtomicLong> counters, Map<String, Long> targets) {
        for (StateType type : CORE_TYPES) {
            AtomicLong counter = counters.get(type.table());
            if (counter != null && counter.get() < targetOf(targets, type.table())) {
                return false;
            }
        }
        AtomicLong trail = counters.get("zdata_trail_fitting");
        return trail == null || trail.get() >= targets.get("zdata_trail_fitting");
    }

    /** 取某张表的目标行数；未显式覆盖时回落到统一的 rowsPerTable。 */
    private long targetOf(Map<String, Long> targets, String table) {
        Long value = targets.get(table);
        return value == null ? Long.MAX_VALUE : value;
    }

    private long targetOf(String table, long fallback) {
        Long value = tableTargets.get(table);
        return value == null ? fallback : value;
    }

    /**
     * 按行补齐稀疏表。服务区/省界称重/省界抓拍/收费站抓拍在真实行程中的命中率很低，
     * 若按行程凑数，生成 1000 万行需要数千万行程，时间不可接受。
     * 这里复用同一套 payload 工厂逐行生成，保证车牌、车型、称重、位置仍然自洽；
     * 每张表独立线程与连接，避免单线程串行成为千万级造数的瓶颈。
     */
    private void fillSparseTables(RoadNetwork network, Map<String, Long> targets,
                                  Map<String, AtomicLong> counters, int maxThreads) throws Exception {
        List<StateType> pending = new ArrayList<StateType>();
        for (StateType type : SPARSE_TYPES) {
            AtomicLong counter = counters.get(type.table());
            if (counter != null && counter.get() < targetOf(targets, type.table())) {
                pending.add(type);
            }
        }
        if (pending.isEmpty()) {
            return;
        }
        // 线程按「表」均分：每张待补的表并发写入，表内再按 perTable 并行
        int perTable = Math.max(1, maxThreads / pending.size());
        int poolSize = perTable * pending.size();
        LOG.info("稀疏表补数启动：待补 {} 张，线程 {}（各表目标 {}）", pending.size(), poolSize, targets);
        ExecutorService pool = Executors.newFixedThreadPool(poolSize);
        List<Future<?>> futures = new ArrayList<Future<?>>();
        for (StateType type : pending) {
            final AtomicLong counter = counters.get(type.table());
            final long target = targetOf(targets, type.table());
            for (int k = 0; k < perTable; k++) {
                final int slot = k;
                futures.add(pool.submit(() -> {
                    try {
                        fillSparseTable(type, network, target, counter, slot);
                    } catch (Exception e) {
                        throw new IllegalStateException("稀疏表补数失败: " + type.table(), e);
                    }
                    return null;
                }));
            }
        }
        pool.shutdown();
        for (Future<?> future : futures) {
            future.get();
        }
    }

    private void fillSparseTable(StateType type, RoadNetwork network, long target, AtomicLong counter, int slot)
            throws Exception {
        if (dryRun) {
            Random random = new Random(seed ^ (type.ordinal() * 0x9E3779B97F4A7C15L) ^ (slot * 0x2545F4914F6CDD1DL));
            EventFactory factory = new EventFactory();
            Instant end = Instant.now();
            Instant start = end.minusSeconds(days * 86400L);
            long generated = 0L;
            while (counter.get() < target) {
                Instant time = start.plusSeconds((long) (random.nextDouble() * days * 86400L));
                SimEvent event = sparseEvent(type, network, factory, random, time, end);
                if (event == null) {
                    continue;
                }
                if (!reserve(counter, target)) {
                    break;
                }
                generated++;
            }
            LOG.info("稀疏表补数完成(DRY-RUN): {} 新增 {} 行", type.table(), generated);
            return;
        }
        if (pipelined) {
            fillSparseTablePipelined(type, network, target, counter, slot);
            return;
        }
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(false);
            tuneForBulkLoad(conn);
            Random random = new Random(seed ^ (type.ordinal() * 0x9E3779B97F4A7C15L) ^ (slot * 0x2545F4914F6CDD1DL));
            EventFactory factory = new EventFactory();
            Instant end = dataEnd == null ? Instant.now().minusSeconds(12 * 3600L) : dataEnd;
            Instant start = end.minusSeconds(days * 86400L);
            TableSchema tableSchema = TableSchema.load(conn, schema, type.table(), PRIMARY_KEYS.get(type));
            long generated = 0L;
            long pendingRows = 0L;
            long lastLog = System.currentTimeMillis();
            CopyRowWriter writer = new CopyRowWriter(conn, tableSchema, 0L, binaryCopy());
            try {
                while (counter.get() < target) {
                    Instant time = start.plusSeconds((long) (random.nextDouble() * days * 86400L));
                    SimEvent event = sparseEvent(type, network, factory, random, time, end);
                    if (event == null) {
                        continue;
                    }
                    if (!reserve(counter, target)) {
                        break;
                    }
                    writer.write(event.getPayloadArray());
                    generated++;
                    pendingRows++;
                    if (commitRows > 0 && pendingRows >= commitRows) {
                        writer.close();
                        conn.commit();
                        writer = new CopyRowWriter(conn, tableSchema, 0L, binaryCopy());
                        pendingRows = 0;
                    }
                    if (System.currentTimeMillis() - lastLog > 30000L) {
                        LOG.info("稀疏表 {} 已生成 {} 行（目标 {}）", type.table(), counter.get(), target);
                        lastLog = System.currentTimeMillis();
                    }
                }
            } catch (Exception primary) {
                // close 失败（例如半行已写入导致 COPY 流异常）不能覆盖真正的业务异常，
                // 否则日志只剩「insufficient data left」这种二次错误，根因被吞。
                try {
                    writer.close();
                } catch (Exception closeError) {
                    primary.addSuppressed(closeError);
                }
                throw primary;
            }
            writer.close();
            conn.commit();
            LOG.info("稀疏表补数完成: {} 新增 {} 行", type.table(), generated);
        }
    }

    /**
     * 稀疏表补数的流水线版本：与主循环共用同一条表级 COPY 流。
     *
     * <p>FREEZE 下补数不能自己开连接（那会再 TRUNCATE 一次，把前面写好的行清空），
     * 只能作为额外 producer 挂到已存在的表通道上。</p>
     */
    private void fillSparseTablePipelined(StateType type, RoadNetwork network, long target,
                                          AtomicLong counter, int slot) throws Exception {
        Random random = new Random(seed ^ (type.ordinal() * 0x9E3779B97F4A7C15L) ^ (slot * 0x2545F4914F6CDD1DL));
        EventFactory factory = new EventFactory();
        Instant end = dataEnd == null ? Instant.now().minusSeconds(12 * 3600L) : dataEnd;
        Instant start = end.minusSeconds(days * 86400L);
        long generated = 0L;
        long lastLog = System.currentTimeMillis();
        // schema 传 null：流水线通道按表名取已建好的通道，不需要再读表结构
        try (RowTarget channel = openChannel(type.table(), null)) {
            while (counter.get() < target) {
                Instant time = start.plusSeconds((long) (random.nextDouble() * days * 86400L));
                SimEvent event = sparseEvent(type, network, factory, random, time, end);
                if (event == null) {
                    continue;
                }
                if (!reserve(counter, target)) {
                    break;
                }
                channel.write(event.getPayloadArray());
                generated++;
                if (System.currentTimeMillis() - lastLog > 30000L) {
                    LOG.info("稀疏表 {} 已生成 {} 行（目标 {}）", type.table(), counter.get(), target);
                    lastLog = System.currentTimeMillis();
                }
            }
        }
        LOG.info("稀疏表补数完成(流水线): {} 新增 {} 行", type.table(), generated);
    }

    /**
     * 原子占位：并发 worker 共享同一个计数器，先 getAndIncrement 再判断是否超目标，
     * 超了立即回退。这样每张表的最终行数严格等于目标值，不会出现 1,000,002 这种偏差。
     */
    private boolean reserve(AtomicLong counter, long target) {
        long assigned = counter.getAndIncrement();
        if (assigned >= target) {
            counter.decrementAndGet();
            return false;
        }
        return true;
    }

    private long countRows(Connection conn, String table) throws Exception {
        try (java.sql.Statement st = conn.createStatement();
             java.sql.ResultSet rs = st.executeQuery("SELECT count(*) FROM " + schema + "." + table)) {
            return rs.next() ? rs.getLong(1) : 0L;
        }
    }

    /** 造数后必须 ANALYZE，否则查询计划会严重偏离（尤其 1000 万行级表）。 */
    private void analyzeTables(List<String> tables) {
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password);
             java.sql.Statement st = conn.createStatement()) {
            for (String table : tables) {
                long begin = System.currentTimeMillis();
                st.execute("ANALYZE " + schema + "." + table);
                LOG.info("ANALYZE {} 完成，耗时 {} ms", table, System.currentTimeMillis() - begin);
            }
        } catch (Exception e) {
            LOG.warn("ANALYZE 失败（可手工执行）: {}", e.getMessage());
        }
    }

    private SimEvent sparseEvent(StateType type, RoadNetwork network, EventFactory factory,
                                 Random random, Instant time, Instant now) {
        VehicleProfile vehicle = VehicleProfile.random(random);
        TripPlan plan = new TripPlan();
        plan.setVehicle(vehicle);
        plan.setEntryTime(time);
        plan.setExitTime(time);
        plan.setDirection(random.nextInt(2));
        plan.setRoad(network.getRoads().get(random.nextInt(network.getRoads().size())));

        TripPoint point;
        switch (type) {
            case SERVICE_AREA_CAPTURE: {
                List<RoadNetwork.ServiceArea> services = network.getServices();
                RoadNetwork.ServiceArea service = services.get(random.nextInt(services.size()));
                point = TripPoint.service(service, time, service.getMileageKm());
                break;
            }
            case BORDER_WEIGHING: {
                List<RoadNetwork.Gantry> borders = borderGantries;
                RoadNetwork.Gantry gantry = borders.isEmpty()
                        ? network.getGantries().get(random.nextInt(network.getGantries().size()))
                        : borders.get(random.nextInt(borders.size()));
                point = TripPoint.gantry(gantry, time, 60 + random.nextInt(40), gantry.getMileageKm());
                break;
            }
            case PROV_CAPTURE: {
                List<RoadNetwork.Gantry> candidates = nonBorderGantries;
                RoadNetwork.Gantry gantry = candidates.isEmpty()
                        ? network.getGantries().get(random.nextInt(network.getGantries().size()))
                        : candidates.get(random.nextInt(candidates.size()));
                point = TripPoint.gantry(gantry, time, 80 + random.nextInt(35), gantry.getMileageKm());
                break;
            }
            default: {
                List<RoadNetwork.TollStation> tolls = network.getTolls();
                RoadNetwork.TollStation toll = tolls.get(random.nextInt(tolls.size()));
                point = TripPoint.toll(toll, time, random.nextBoolean());
                break;
            }
        }
        plan.getPoints().add(point);
        return factory.singleEvent(plan, point, random, now);
    }

    /**
     * 与 Flink 作业完全一致的口径（{@link TrailTypePolicy#CROSS_PROVINCE}）：
     * 出入口都在本省 = 1（路段），跨省 / 门架端点 / 不完整 = 0（跨省全程）。
     *
     * <p>造数必须复用同一策略，否则「跨省全程屏蔽」（trailtype=0）这类查询在千万级数据集上
     * 永远返回空，压测数字就是假的。
     */
    private int trailTypeOf(TripPlan plan) {
        EnterExitInfo entry = new EnterExitInfo();
        entry.setStationId(plan.getEntryToll().getCode());
        entry.setStationName(plan.getEntryToll().getName());
        entry.setTime(plan.getEntryTime());
        EnterExitInfo exit = new EnterExitInfo();
        exit.setStationId(plan.getExitToll().getCode());
        exit.setStationName(plan.getExitToll().getName());
        exit.setTime(plan.getExitTime());
        return TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.CROSS_PROVINCE, HOME_PROVINCE);
    }

    private StateType stateTypeOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
                return StateType.FEE_STATION_ENTER;
            case TOLL_EXIT:
                return StateType.FEE_STATION_EXIT;
            case SERVICE:
                return StateType.SERVICE_AREA_CAPTURE;
            case BORDER:
                return StateType.PROV_CAPTURE;
            default:
                return StateType.GANTRY_CAPTURE;
        }
    }

    private String locationCodeOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                // 与 API 收费站字典一致：station:<tollCode> 可直接命中 szdnTollMap
                return "station:" + point.getToll().getCode();
            case SERVICE: {
                String ip = point.getService().getIp();
                return ip != null && !ip.trim().isEmpty()
                        ? "serviceip:" + ip.trim() : "service:" + point.getService().getCode();
            }
            case BORDER:
                return "gantryid:" + point.getGantry().getCode();
            default: {
                String ip = point.getGantry().getIp();
                return ip != null && !ip.trim().isEmpty()
                        ? "gantryip:" + ip.trim() : "gantry:" + point.getGantry().getCode();
            }
        }
    }

    private String locationIdOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getCode();
            case SERVICE:
                return point.getService().getCode();
            default:
                return point.getGantry().getCode();
        }
    }

    private String sectionOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getSectionCode();
            case SERVICE:
                return null;
            default:
                return point.getGantry().getSectionCode();
        }
    }

    private String orgOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getOrgCode();
            case SERVICE:
                return point.getService().getOrgCode();
            default:
                return point.getGantry().getOrgCode();
        }
    }

    private String pileOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getPileNo();
            case SERVICE:
                return point.getService().getPileNo();
            default:
                return point.getGantry().getPileNo();
        }
    }

    private Double lonOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getLon();
            case SERVICE:
                return point.getService().getLon();
            default:
                return point.getGantry().getLon();
        }
    }

    private Double latOf(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getLat();
            case SERVICE:
                return point.getService().getLat();
            default:
                return point.getGantry().getLat();
        }
    }
}
