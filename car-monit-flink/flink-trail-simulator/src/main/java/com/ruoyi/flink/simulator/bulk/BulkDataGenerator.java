/*
 * @description 千万级仿真数据生成器。按现有 ODS 表结构批量生成「时空自洽」的流水：
 *              每张表的数据都来自同一批行程计划，因此门架抓拍与卡口交易可以互相印证，
 *              轨迹表也能据此还原出完整路线。写入走 COPY，单表千万级可在分钟级完成。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-simulator.jar --mode=bulk --rows=10000000 --days=90
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.id.SnowflakeIdGenerator;
import com.ruoyi.flink.common.jdbc.CopyRowWriter;
import com.ruoyi.flink.common.jdbc.Opt2OdsMapper;
import com.ruoyi.flink.common.jdbc.PipelinedCopyTarget;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.common.jdbc.TableSchema;
import com.ruoyi.flink.common.model.EnterExitInfo;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.model.TrailTypePolicy;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.time.FastTime;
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
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Instant;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicInteger;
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
        // opt2 扩展表（1:1 随主表写入）
        TABLE_ALIASES.put("prov_ext", "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext");
        TABLE_ALIASES.put("fee_ext", "ods_lwzxsfsj_fee_records_01_ext");
        TABLE_ALIASES.put("enter_ext", "ods_lwzxsfsj_fee_station_enter_01_ext");
        TABLE_ALIASES.put("exit_ext", "ods_lwzxsfsj_fee_station_exit_01_ext");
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
     * opt2 模式：按 opt2 表结构写入（小写列名、维表数值 id、金额分口径、码表短码），
     * 并按同一 big_id 1:1 写入 4 张 {@code *_ext} 扩展表（39 号设计）。
     * 轨迹表同步改为 opt2 布局（trailpoints_bin codec v2 + cid bytea）。
     */
    private boolean opt2 = false;

    /** bulk 模式只造指定来源表（--tables=gantry,fee），null 表示全部主表。 */
    private String bulkTablesSpec;

    /** opt2 主键雪花 workerId 发号（避开 Flink 默认 0 号 subtask）。 */
    private final AtomicInteger opt2SnowflakeWorkerSeq = new AtomicInteger(100);

    /** opt2 上下文（映射器 / ext 表结构 / 维表字典），generate 阶段加载一次，多 worker 只读共享。 */
    private Opt2Context opt2Context;

    /** opt2 轨迹表 big_id 发号器（跨 worker 唯一）。 */
    private final AtomicLong opt2TrailIdSeq = new AtomicLong(730000000000000000L);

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
     * 分区表直写 COPY FREEZE：PG18 不允许对分区父表执行 COPY FREEZE，
     * 因此按 extime 路由到 leaf 分区，每分区单事务 TRUNCATE + COPY FREEZE。
     * 收益：零 WAL、页级 all-visible（免全量 VACUUM），且每分区一条独立 COPY 流可并行写。
     */
    private boolean trailPartitionFreeze = false;

    /**
     * 可选：trail 分区直写 FREEZE 只装载指定月份（yyyyMM 逗号分隔）的 leaf 分区。
     * 用于避免向 12+ 个预建空分区各自开启 TRUNCATE+COPY 事务，避免触碰无关分区。
     */
    private String trailPartitionMonths;

    /** leaf 分区路由表（按 extime 下界升序）。 */
    private final List<TrailPartition> trailPartitions = new ArrayList<TrailPartition>();

    private static final class TrailPartition {
        final String name;
        final java.time.LocalDateTime from;
        final java.time.LocalDateTime to;
        final boolean isDefault;

        TrailPartition(String name, java.time.LocalDateTime from, java.time.LocalDateTime to, boolean isDefault) {
            this.name = name;
            this.from = from;
            this.to = to;
            this.isDefault = isDefault;
        }

        /** 与 FastTime.OFFSET_SECONDS(+8h) / binary COPY 写入 timestamp without time zone 的北京墙钟口径一致。 */
        boolean contains(java.time.Instant ts) {
            java.time.LocalDateTime ldt = ts.atZone(java.time.ZoneId.of("Asia/Shanghai")).toLocalDateTime();
            return !isDefault && !ldt.isBefore(from) && ldt.isBefore(to);
        }
    }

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

    /** 启用分区表 leaf 直写 COPY FREEZE（仅 --freeze + seedTrails 时生效）。 */
    public BulkDataGenerator withTrailPartitionFreeze(boolean enabled) {
        this.trailPartitionFreeze = enabled;
        return this;
    }

    /** 指定 trail leaf FREEZE 只打开哪些 yyyyMM 月份分区（逗号分隔）。 */
    public BulkDataGenerator withTrailPartitionMonths(String months) {
        this.trailPartitionMonths = months;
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

    /** 限制 bulk 模式只生成指定来源主表（逗号分隔短名或表名），ext 仍随主表 1:1。 */
    public BulkDataGenerator withBulkTables(String spec) {
        this.bulkTablesSpec = spec == null || spec.trim().isEmpty() ? null : spec.trim();
        return this;
    }

    /** 启用 opt2 表结构造数（含 4 张 *_ext 扩展表 1:1 写入）。 */
    public BulkDataGenerator withOpt2(boolean enabled) {
        this.opt2 = enabled;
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
        java.util.Set<String> selectedMain = new java.util.HashSet<String>();
        if (bulkTablesSpec != null) {
            for (String item : bulkTablesSpec.split(",")) {
                String key = item.trim();
                if (!key.isEmpty()) {
                    selectedMain.add(TABLE_ALIASES.containsKey(key) ? TABLE_ALIASES.get(key) : key);
                }
            }
        }
        for (StateType type : PRIMARY_KEYS.keySet()) {
            if (!selectedMain.isEmpty() && !selectedMain.contains(type.table())) {
                continue;
            }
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
        if (opt2) {
            // ext 表随主表 1:1 写入：默认目标 = 主表目标，可被 --table-rows=fee_ext=... 显式覆盖
            List<String> extTables = new ArrayList<String>();
            for (StateType type : PRIMARY_KEYS.keySet()) {
                String extTable = Opt2OdsMapper.extTableOf(type);
                if (extTable != null && tables.contains(type.table()) && !tables.contains(extTable)) {
                    extTables.add(extTable);
                }
            }
            for (String extTable : extTables) {
                String mainTable = extTable.substring(0, extTable.length() - "_ext".length());
                tables.add(extTable);
                counters.put(extTable, new AtomicLong());
                targets.put(extTable, tableTargets.containsKey(extTable)
                        ? tableTargets.get(extTable) : targetOf(targets, mainTable));
            }
            opt2Context = loadOpt2Context();
            opt2TrailIdSeq.set(730000000000000000L);
            opt2SnowflakeWorkerSeq.set(100);
            LOG.info("opt2 造数模式：扩展表 {} 张（{}），轨迹使用 codec v2 二进制布局",
                    extTables.size(), extTables);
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
        if (freezeCopy && (commitRows > 0 || dryRun || resume)) {
            throw new IllegalArgumentException("--freeze 只能配合单事务（commit-rows=0）且不能使用断点续跑："
                    + "FREEZE 要求表在当前事务内被 TRUNCATE，分批提交/续跑会破坏该前提");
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
            openPipelines(workers, tables);
        }
        ExecutorService pool = Executors.newFixedThreadPool(workers);
        List<Future<?>> futures = new ArrayList<Future<?>>();
        try {
            // 确定性并行（68 号 §6 P1-4）：把各表目标行数按 worker 下标静态切分，
            // 每个 worker 只用自己的局部计数器与配额推进，互不竞争共享状态；
            // 配合「按 worker 派生的随机种子 + 确定性雪花时钟」，同 seed/threads 下
            // 每个 worker 生成的行集合逐行一致（与线程调度顺序无关）。
            Map<String, Long> remaining = new LinkedHashMap<String, Long>();
            for (String table : tables) {
                remaining.put(table, Math.max(0L, targets.get(table) - counters.get(table).get()));
            }
            for (int i = 0; i < workers; i++) {
                final int workerIndex = i;
                final long workerSeed = seed + i * 7919L;
                final Map<String, Long> quota = splitQuota(remaining, i, workers);
                final Map<String, AtomicLong> localCounters = new LinkedHashMap<String, AtomicLong>();
                for (String table : tables) {
                    localCounters.put(table, new AtomicLong());
                }
                futures.add(pool.submit(() -> {
                    try {
                        runWorker(workerSeed, workerIndex, network, quota, localCounters, vehiclePool);
                    } catch (Exception e) {
                        throw new IllegalStateException("造数线程失败", e);
                    } finally {
                        for (String table : tables) {
                            counters.get(table).addAndGet(localCounters.get(table).get());
                        }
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
                IndexMaintenance.recreateFromScript(conn, IndexMaintenance.resolveIndexScript(opt2));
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
    private void openPipelines(int workers, java.util.Collection<String> tables) throws Exception {
        int queueDepth = Math.max(8, workers * 4);
        int poolSize = workers * 2 + 2;
        try (Connection meta = DriverManager.getConnection(jdbcUrl, user, password)) {
            for (StateType type : PRIMARY_KEYS.keySet()) {
                if (!tables.contains(type.table())) {
                    continue;
                }
                TableSchema tableSchema = TableSchema.load(meta, schema, type.table(), PRIMARY_KEYS.get(type));
                pipelines.put(type.table(), newPipeline(tableSchema, queueDepth, poolSize));
            }
            if (opt2) {
                // opt2 扩展表与主表各自独立 COPY 流，同样需要 FREEZE 流水线通道
                for (String table : tables) {
                    if (table.endsWith("_ext") && !pipelines.containsKey(table)) {
                        TableSchema extSchema = TableSchema.load(meta, schema, table, "big_id");
                        pipelines.put(table, newPipeline(extSchema, queueDepth, poolSize));
                    }
                }
            }
            if (seedTrails) {
                if (trailPartitionFreeze) {
                    loadTrailPartitions(meta);
                    for (TrailPartition part : trailPartitions) {
                        TableSchema leafSchema = TableSchema.load(meta, schema, part.name, "cid");
                        pipelines.put(part.name, newPipeline(leafSchema, queueDepth, poolSize));
                    }
                    LOG.info("分区直写 FREEZE 就绪：{} 个 leaf 分区各 1 条写线程", trailPartitions.size());
                } else {
                    TableSchema trailSchema = TableSchema.load(meta, schema, "zdata_trail_fitting", "cid");
                    pipelines.put("zdata_trail_fitting", newPipeline(trailSchema, queueDepth, poolSize));
                }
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

    /**
     * 读取 zdata_trail_fitting 的 leaf 分区边界，把 PostgreSQL 的 timestamp 文本按 JVM 本地时区解析（与 pgjdbc binary COPY 一致）。
     * 必须与 Binary COPY 写入 timestamp without time zone 的时区口径一致（模拟器内部时间均为 UTC）。
     */
    private void loadTrailPartitions(Connection meta) throws Exception {
        trailPartitions.clear();
        String sql = "SELECT c.relname, pg_get_expr(c.relpartbound, c.oid) "
                + "FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid "
                + "WHERE i.inhparent = '" + schema + ".zdata_trail_fitting'::regclass "
                + "  AND c.relkind = 'r' ORDER BY c.relname";
        java.util.regex.Pattern range = java.util.regex.Pattern.compile(
                "FOR VALUES FROM \\('([^']+)'\\) TO \\('([^']+)'\\)");
        java.time.format.DateTimeFormatter fmt = java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss[.SSSSSS]");
        try (Statement st = meta.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String name = rs.getString(1);
                String expr = rs.getString(2);
                java.util.regex.Matcher m = range.matcher(expr == null ? "" : expr);
                if (m.find()) {
                    java.time.LocalDateTime from = java.time.LocalDateTime.parse(m.group(1), fmt);
                    java.time.LocalDateTime to = java.time.LocalDateTime.parse(m.group(2), fmt);
                    trailPartitions.add(new TrailPartition(name, from, to, false));
                } else {
                    trailPartitions.add(new TrailPartition(name, null, null, true));
                }
            }
        }
        if (trailPartitionMonths != null && !trailPartitionMonths.trim().isEmpty()) {
            java.util.Set<String> allowed = new java.util.HashSet<String>();
            for (String m : trailPartitionMonths.split(",")) {
                if (!m.trim().isEmpty()) {
                    allowed.add(m.trim());
                }
            }
            java.util.List<TrailPartition> filtered = new ArrayList<TrailPartition>();
            for (TrailPartition p : trailPartitions) {
                if (!p.isDefault && p.name.length() >= 6
                        && allowed.contains(p.name.substring(p.name.length() - 6))) {
                    filtered.add(p);
                }
            }
            trailPartitions.clear();
            trailPartitions.addAll(filtered);
        }
        if (trailPartitions.isEmpty()) {
            throw new IllegalStateException("未找到 zdata_trail_fitting 的匹配 leaf 分区，无法启用分区直写 FREEZE (months="
                    + trailPartitionMonths + ")");
        }
        trailPartitions.sort((a, b) -> {
            if (a.isDefault) return 1;
            if (b.isDefault) return -1;
            return a.from.compareTo(b.from);
        });
        for (TrailPartition p : trailPartitions) {
            LOG.info("  分区路由: {} -> [{} , {}){}", p.name, p.from, p.to, p.isDefault ? " DEFAULT" : "");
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
        boolean writeTrail(TrailRowBuilder builder, TripPlan plan, java.util.Set<StateType> needed) throws Exception;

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
        public boolean writeTrail(TrailRowBuilder builder, TripPlan plan, java.util.Set<StateType> needed) throws Exception {
            return builder.writeTo(writer, plan, needed);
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
        public boolean writeTrail(TrailRowBuilder builder, TripPlan plan, java.util.Set<StateType> needed) throws Exception {
            return builder.writeTo(producer.writer(), plan, needed);
        }

        @Override
        public void close() throws Exception {
            producer.close();
        }
    }

    /**
     * 分区直写 FREEZE 通道：每个 worker 持有一组 producer，按行程 extime 路由到对应 leaf 分区。
     * 行仍由同一个 TrailRowBuilder 编码一次，仅把写目标切到对应分区的 COPY 缓冲。
     */
    private final class PartitionFreezeChannel implements RowTarget {
        private final Map<String, PipelinedCopyTarget.Producer> producers =
                new LinkedHashMap<String, PipelinedCopyTarget.Producer>();

        private PipelinedCopyTarget.Producer producerFor(java.time.Instant ts) throws Exception {
            TrailPartition chosen = null;
            for (TrailPartition p : trailPartitions) {
                if (p.contains(ts)) {
                    chosen = p;
                    break;
                }
            }
            if (chosen == null) {
                for (TrailPartition p : trailPartitions) {
                    if (p.isDefault) {
                        chosen = p;
                        break;
                    }
                }
            }
            if (chosen == null) {
                throw new IllegalStateException("无匹配分区: extime=" + ts);
            }
            PipelinedCopyTarget.Producer producer = producers.get(chosen.name);
            if (producer == null) {
                producer = pipelines.get(chosen.name).newProducer();
                producers.put(chosen.name, producer);
            }
            return producer;
        }

        @Override
        public void write(Payload payload) throws Exception {
            throw new UnsupportedOperationException("PartitionFreezeChannel 仅用于轨迹行");
        }

        @Override
        public boolean writeTrail(TrailRowBuilder builder, TripPlan plan, java.util.Set<StateType> needed) throws Exception {
            // codev3 zdata_trail_fitting 分区键为 entime（writeOpt2 写 plan.getEntryTime()），
            // 必须按 entime 路由；按 exitTime 路由会让跨月行程写入错误 leaf 报 out of bounds。
            return builder.writeTo(producerFor(plan.getEntryTime()).writer(), plan, needed);
        }

        @Override
        public void close() throws Exception {
            Exception failure = null;
            for (PipelinedCopyTarget.Producer p : producers.values()) {
                try {
                    p.close();
                } catch (Exception e) {
                    if (failure == null) failure = e;
                }
            }
            if (failure != null) throw failure;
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

    /** 把各表剩余目标按 worker 下标静态切分（前 N-1 个按 floor 取整，余数留给最后一个）。 */
    static Map<String, Long> splitQuota(Map<String, Long> remaining, int index, int workers) {
        Map<String, Long> quota = new LinkedHashMap<String, Long>();
        for (Map.Entry<String, Long> e : remaining.entrySet()) {
            long total = e.getValue() == null ? 0L : e.getValue();
            long from = total * index / workers;
            long to = total * (index + 1) / workers;
            quota.put(e.getKey(), Math.max(0L, to - from));
        }
        return quota;
    }

    private void runWorker(long workerSeed, int workerIndex, RoadNetwork network, Map<String, Long> targets,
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
        final Opt2RowWriter opt2Writer = opt2
                ? new Opt2RowWriter(opt2Context, counters, targets, 100 + workerIndex) : null;
        // 轨迹 big_id 按 worker 分段（每段 1e14），跨线程互不干扰且可逐行复现
        AtomicLong trailIdSeq = new AtomicLong(730000000000000000L + workerIndex * 100000000000000L);
        TrailRowBuilder trailRowBuilder = seedTrails
                ? new TrailRowBuilder(trailSchema, opt2, opt2Context, trailIdSeq) : null;

        Random random = new Random(workerSeed);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Instant end = dataEnd == null ? Instant.now().minusSeconds(12 * 3600L) : dataEnd;
        Instant start = end.minusSeconds(days * 86400L);

        EventFactory.EventSink sink = (type, payload) -> {
            if (opt2Writer != null) {
                opt2Writer.write(type, payload);
                return;
            }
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
                        trailChannel[0] = (pipelined && trailPartitionFreeze)
                                ? new PartitionFreezeChannel()
                                : openChannel("zdata_trail_fitting", trailSchema);
                    }
                    if (!trailChannel[0].writeTrail(trailRowBuilder, plan, needed)) {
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
            if (opt2Writer != null) {
                try {
                    opt2Writer.close();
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

        /** opt2 轨迹行按列名写入（trailpoints_bin / cid bytea / big_id）。 */
        private final boolean opt2;
        private final Opt2Context opt2Context;
        private final AtomicLong opt2IdSeq;
        private Payload opt2Payload;

        private final List<TrailPoint> points = new ArrayList<TrailPoint>();
        private TrailPoint[] pool = new TrailPoint[0];

        private TrailRowBuilder(TableSchema trailSchema, boolean opt2, Opt2Context opt2Context,
                                AtomicLong opt2IdSeq) {
            List<TableSchema.Column> columns = trailSchema.getColumns();
            String pointsColumn = opt2 ? "trailpoints_bin" : "trailpoints";
            int index = -1;
            for (int i = 0; i < columns.size(); i++) {
                if (pointsColumn.equalsIgnoreCase(columns.get(i).getName())) {
                    index = i;
                }
            }
            if (index < 0) {
                throw new IllegalStateException("zdata_trail_fitting 缺少 " + pointsColumn + " 列"
                        + (opt2 ? "（当前是 legacy 结构，请加 --opt2=true 或检查迁移）" : ""));
            }
            this.trailPointsIndex = index;
            this.opt2 = opt2;
            this.opt2Context = opt2Context;
            this.opt2IdSeq = opt2IdSeq;
            if (opt2) {
                this.opt2Payload = new Payload("zdata_trail_fitting");
            }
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
        private boolean writeTo(CopyRowWriter writer, TripPlan plan,
                                java.util.Set<StateType> needed) throws Exception {
            points.clear();
            int used = 0;
            for (int i = 0; i < plan.getPoints().size(); i++) {
                TripPoint point = plan.getPoints().get(i);
                switch (point.getKind()) {
                    case TOLL_ENTRY:
                    case TOLL_EXIT: {
                        StateType stationState = point.getKind() == TripPoint.Kind.TOLL_ENTRY
                                ? StateType.FEE_STATION_ENTER : StateType.FEE_STATION_EXIT;
                        if (isNeeded(needed, stationState)) {
                            used = appendPoint(used, plan, point, stationState);
                        }
                        // 收费站抓拍：出入口点各产生一条 StationCapture（68 号 §6 P1-5 补齐 8/8）
                        if (isNeeded(needed, StateType.STATION_CAPTURE)) {
                            used = appendPoint(used, plan, point, StateType.STATION_CAPTURE);
                        }
                        break;
                    }
                    case SERVICE:
                        if (point.isCaptured() && isNeeded(needed, StateType.SERVICE_AREA_CAPTURE)) {
                            used = appendPoint(used, plan, point, StateType.SERVICE_AREA_CAPTURE);
                        }
                        break;
                    case BORDER: {
                        // 省界点可同时产生 4 类流水：牌识抓拍、门架交易、省界抓拍、称重
                        if (isNeeded(needed, StateType.GANTRY_CAPTURE)) {
                            used = appendPoint(used, plan, point, StateType.GANTRY_CAPTURE);
                        }
                        if (isNeeded(needed, StateType.FEE_RECORD) && EventFactory.feeRecordEmitted(plan, point)) {
                            used = appendPoint(used, plan, point, StateType.FEE_RECORD);
                        }
                        if (isNeeded(needed, StateType.PROV_CAPTURE)
                                && EventFactory.provCaptured(plan.getVehicle().getPlateCore(),
                                        point.getGantry().getCode(), point.getTime())) {
                            used = appendPoint(used, plan, point, StateType.PROV_CAPTURE);
                        }
                        if (isNeeded(needed, StateType.BORDER_WEIGHING) && EventFactory.weighSampled(plan, point)) {
                            used = appendPoint(used, plan, point, StateType.BORDER_WEIGHING);
                        }
                        break;
                    }
                    case GANTRY:
                    default:
                        if (point.isCaptured() && isNeeded(needed, StateType.GANTRY_CAPTURE)) {
                            used = appendPoint(used, plan, point, StateType.GANTRY_CAPTURE);
                        }
                        if (isNeeded(needed, StateType.FEE_RECORD) && EventFactory.feeRecordEmitted(plan, point)) {
                            used = appendPoint(used, plan, point, StateType.FEE_RECORD);
                        }
                        break;
                }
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
            if (opt2) {
                return writeOpt2(writer, plan, cid);
            }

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

        /**
         * opt2 轨迹行：按列名写入 {@code zdata_trail_fitting}（19 列 + 版本列），
         * 轨迹点走 codec v3（8 态），cid 为 16 字节原始 md5（= md5(plate|最早点 sourceKey)，
         * 与实时链路 TraitAggregateFunction 的锚点规则一致，不再叠 |rowId 造成重放漂移）。
         */
        private boolean writeOpt2(CopyRowWriter writer, TripPlan plan, String ignoredCid) throws Exception {
            long rowId = opt2IdSeq.incrementAndGet();
            byte[] blob = TrailPointBinaryCodec.encodeTrailPointsV3(points, opt2Context.resolver);
            int pointCount = blob.length > 1 ? (blob[1] & 0xFF) : 0;
            if (pointCount < 2) {
                return false;
            }
            VehicleProfile vehicle = plan.getVehicle();
            // cid 锚点必须取「编码后真正落库的最早一点」：无法定位的点会被编码器丢弃，
            // 若用丢弃前的首点做锚点，cid 就无法由轨迹点集合复算（实测 233/10000 条对不上）。
            List<TrailPointBinaryCodec.BinaryPoint> encoded =
                    TrailPointBinaryCodec.decodeAny(blob);
            String anchorUuid = anchorUuidOf(encoded.get(0));
            byte[] cidBytes = TrailPointBinaryCodec.parseUuid16(
                    Hashing.trailCid(vehicle.getPlateCore(), anchorUuid));
            if (cidBytes == null) {
                return false;
            }
            Payload p = opt2Payload;
            p.reset();
            p.put("big_id", rowId);
            // 67 号版本管理：批量造数产物为首次发布版本（version_no=1）；
            // updated_at 取数据集右边界（固定值）而非墙钟，保证同 seed 造数逐行可复现
            p.put("version_no", (short) 1);
            p.put("updated_at", dataEnd == null ? plan.getExitTime() : dataEnd);
            p.put("extime", plan.getExitTime());
            // 行级唯一微秒偏移（全局 rowId 驱动，最大 <1s）：消除 20 万车牌池下 5000 万行同秒生日碰撞，保持 cid 与 pointUuid 契约不变
            p.put("entime", plan.getEntryTime().plusNanos((rowId % 1000000L) * 1000L));
            p.put("en_station_id", opt2Context.tollByCode.get(plan.getEntryToll().getCode()));
            p.put("ex_station_id", opt2Context.tollByCode.get(plan.getExitToll().getCode()));
            p.put("en_lane_id", (short) (1 + Math.floorMod(plan.getSalt(), 6L)));
            p.put("ex_lane_id", (short) (1 + Math.floorMod(plan.getSalt() / 7L, 6L)));
            p.put("en_axle_count", (short) vehicle.getAxleCount());
            p.put("en_vehicle_class", (short) vehicle.getVehicleClass());
            p.put("ex_vehicle_class", (short) vehicle.getVehicleClass());
            p.put("en_vehicle_type", (short) vehicle.getVehicleTypeCode());
            p.put("ex_vehicle_type", (short) vehicle.getVehicleTypeCode());
            p.put("en_weight", vehicle.getWeightKg());
            p.put("ex_weight", vehicle.getWeightKg());
            p.put("trail_type", (short) trailTypeOf(plan));
            p.put("point_count", (short) pointCount);
            p.put("plate", vehicle.getPlateNumber());
            p.put("trailpoints_bin", blob);
            p.put("cid", cidBytes);
            writer.write(p);
            return true;
        }

        private int appendPoint(int used, TripPlan plan, TripPoint point, StateType stateType) {
            TrailPoint tp = pointAt(used);
            fill(tp, plan, point, stateType);
            points.add(tp);
            return used + 1;
        }

        private boolean isNeeded(java.util.Set<StateType> needed, StateType type) {
            // 轨迹行点集只取决于行程本身与捕获/收费判定，不应受 ODS 造数目标缺口(--tables=trail 时 needed 为空)影响
            return true;
        }

        private void fill(TrailPoint tp, TripPlan plan, TripPoint point, StateType stateType) {
            tp.setCaptureTime(point.getTime());
            tp.setPlateNumber(plan.getVehicle().getPlateNumber());
            tp.setStateType(stateType);
            // 标识契约（67/68 号）：轨迹点 pointUuid == 对应流水的业务键（收费三表 cid / 抓拍五表 datauuid），
            // 与 EventFactory 用同一自然键（类型|车牌|位置|行程点基准时间）推导，不再自造 UUID。
            String key = stateType.code() + "|" + plan.getVehicle().getPlateCore() + "|"
                    + eventLocationKey(point) + "|" + FastTime.dbTime(point.getTime());
            String pointUuid = (stateType == StateType.FEE_STATION_ENTER
                    || stateType == StateType.FEE_STATION_EXIT || stateType == StateType.FEE_RECORD)
                    ? Hashing.md5Hex(key)
                    : com.ruoyi.flink.common.util.UuidV7.fromSeed(
                            point.getTime().toEpochMilli(), key).toString();
            tp.setPointUuid(pointUuid);
            String locCode = locationCodeOf(point);
            tp.setLocationCode(locCode);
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

    // ------------------------------------------------------------------
    // opt2 造数支持（主表 + 4 张 *_ext 扩展表 1:1）
    // ------------------------------------------------------------------

    /** opt2 造数上下文：映射器 / 扩展表结构 / 维表字典（generate 阶段加载一次，多 worker 只读共享）。 */
    static final class Opt2Context {
        final Opt2OdsMapper mapper;
        final Map<String, TableSchema> extSchemas;
        final TrailPointBinaryCodec.LocationResolver resolver;
        final Map<String, Integer> tollByCode;
        final Map<String, TrailPointBinaryCodec.ResolvedLocation> locByCode;
        final Map<String, TrailPointBinaryCodec.ResolvedLocation> locByName;

        Opt2Context(Opt2OdsMapper mapper, Map<String, TableSchema> extSchemas,
                    Map<String, Integer> tollByCode,
                    Map<String, TrailPointBinaryCodec.ResolvedLocation> locByCode,
                    Map<String, TrailPointBinaryCodec.ResolvedLocation> locByName) {
            this.mapper = mapper;
            this.extSchemas = extSchemas;
            this.resolver = point -> {
                String lid = point.getLocationId();
                String code = point.getLocationCode();
                TrailPointBinaryCodec.ResolvedLocation loc =
                        lid != null ? locByCode.get(lid) : null;
                if (loc == null && code != null) loc = locByCode.get(code);
                if (loc == null && lid != null) loc = locByName.get(lid);
                if (loc == null && code != null) loc = locByName.get(code);
                return loc;
            };
            this.tollByCode = tollByCode;
            this.locByCode = locByCode;
            this.locByName = locByName;
        }
    }

    /** 加载 opt2 映射字典（真实 ODS 主表 / opt2_code_map）、4 张 ext 表结构、收费站与位置映射。 */
    private Opt2Context loadOpt2Context() throws Exception {
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            Opt2OdsMapper.Dictionaries dict = Opt2OdsMapper.Dictionaries.load(conn, schema);
            Opt2OdsMapper mapper = new Opt2OdsMapper(dict);
            Map<String, TableSchema> extSchemas = new LinkedHashMap<String, TableSchema>();
            for (String extTable : new String[]{
                    "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext",
                    "ods_lwzxsfsj_fee_records_01_ext",
                    "ods_lwzxsfsj_fee_station_enter_01_ext",
                    "ods_lwzxsfsj_fee_station_exit_01_ext"}) {
                try {
                    extSchemas.put(extTable, TableSchema.load(conn, schema, extTable, "big_id"));
                } catch (SQLException e) {
                    LOG.warn("opt2 ext 表不可用，跳过该扩展表: {} ({})", extTable, e.getMessage());
                }
            }
            Map<String, Integer> tollByCode = new HashMap<String, Integer>();
            // ODS 无 OBU 主表，不再从 dim_obu 取 seed 反推键；obu_id 保持 null
            List<String> obuSns = new ArrayList<String>();
            VehicleProfile.setObuSnPool(obuSns);
            try (Statement st = conn.createStatement();
                 ResultSet rs = st.executeQuery(
                         "SELECT id, toll_code, state_code, state_code_merge, toll_code_merge, hex_code FROM " + schema + ".ods_szdn_toll")) {
                while (rs.next()) {
                    int id = rs.getInt(1);
                    for (int i = 2; i <= 6; i++) {
                        String code = rs.getString(i);
                        if (code != null && !code.trim().isEmpty()) {
                            tollByCode.putIfAbsent(code.trim(), id);
                        }
                    }
                }
            }
            Map<String, TrailPointBinaryCodec.ResolvedLocation> locByCode =
                    new HashMap<String, TrailPointBinaryCodec.ResolvedLocation>();
            Map<String, TrailPointBinaryCodec.ResolvedLocation> locByName =
                    new HashMap<String, TrailPointBinaryCodec.ResolvedLocation>();
            try (Statement st = conn.createStatement();
                 ResultSet rs = st.executeQuery(
                         "SELECT id, raw_code, standard_code, name, longitude, latitude FROM "
                         + schema + ".zdata_location_dict")) {
                while (rs.next()) {
                    int id = rs.getInt(1);
                    String raw = rs.getString(2);
                    String code = rs.getString(3);
                    String name = rs.getString(4);
                    Integer lon = rs.getObject(5) == null ? null
                            : (int) Math.round(rs.getDouble(5) * 1000000D);
                    Integer lat = rs.getObject(6) == null ? null
                            : (int) Math.round(rs.getDouble(6) * 1000000D);
                    TrailPointBinaryCodec.ResolvedLocation loc =
                            new TrailPointBinaryCodec.ResolvedLocation(id, lon, lat);
                    if (raw != null && !raw.trim().isEmpty()) {
                        locByCode.putIfAbsent(raw.trim(), loc);
                    }
                    if (code != null && !code.trim().isEmpty()) {
                        locByCode.putIfAbsent(code.trim(), loc);
                    }
                    if (name != null && !name.trim().isEmpty()) {
                        locByName.putIfAbsent(name.trim(), loc);
                    }
                }
            }
            LOG.info("opt2 上下文就绪：ext 表 {} 张，收费站映射 {} 条，位置 code/name 映射 {} 条，码表域 {} 个，OBU 池 {} 条",
                    extSchemas.size(), tollByCode.size(), locByCode.size() + locByName.size(),
                    dict.codeMap.size(), obuSns.size());
            return new Opt2Context(mapper, extSchemas, tollByCode, locByCode, locByName);
        }
    }

    /** 取一条 legacy payload 的业务采集时间（epoch 毫秒），与 Flink 侧 captureMs 口径一致。 */
    private static long captureMsOf(StateType type, Map<String, Object> payload) {
        Object v;
        switch (type) {
            case GANTRY_CAPTURE:
            case STATION_CAPTURE:
                v = payload.get("snapshottimeunix");
                break;
            case PROV_CAPTURE:
                v = payload.get("headcapturetimeunix");
                break;
            case FEE_RECORD:
                v = payload.get("transtime");
                break;
            case FEE_STATION_ENTER:
                v = payload.get("entime");
                break;
            case FEE_STATION_EXIT:
                v = payload.get("extime");
                break;
            case BORDER_WEIGHING:
                v = payload.get("checktime");
                break;
            case SERVICE_AREA_CAPTURE:
                v = payload.get("crosstime");
                break;
            default:
                v = null;
        }
        if (v instanceof Number) {
            return ((Number) v).longValue() * 1000L;
        }
        if (v != null) {
            Instant inst = TimeSupport.parse(v.toString());
            if (inst != null) {
                return inst.toEpochMilli();
            }
        }
        return System.currentTimeMillis();
    }

    /**
     * opt2 行写入器：legacy payload → opt2 主表行 + ext 行（同一 big_id），
     * 按表名维护 COPY 通道与可复用 Payload，每个 worker 独占一个实例。
     */
    private final class Opt2RowWriter implements AutoCloseable {

        private final Opt2Context ctx;
        private final Map<String, AtomicLong> counters;
        private final Map<String, Long> targets;
        private final Map<String, TableSchema> schemas = new LinkedHashMap<String, TableSchema>();
        private final Map<String, RowTarget> channels = new LinkedHashMap<String, RowTarget>();
        private final Map<String, Payload> scratch = new LinkedHashMap<String, Payload>();
        private final SnowflakeIdGenerator snowflake;
        /** 收费流水热路径：主表/扩展表各一个复用 Payload 与写入通道，避免每行 Map 分配与拷贝。 */
        private Payload fastMainPayload;
        private Payload fastExtPayload;
        private RowTarget fastMainChannel;
        private RowTarget fastExtChannel;

        private Opt2RowWriter(Opt2Context ctx, Map<String, AtomicLong> counters, Map<String, Long> targets,
                              int workerId)
                throws Exception {
            this.ctx = ctx;
            this.counters = counters;
            this.targets = targets;
            // 确定性雪花：worker_id 固定、时钟用「数据集右边界 + 单调 tick」，
            // 同 seed/并行度下 big_id 逐行一致（不再依赖墙钟与共享序列）
            final long baseMs = (dataEnd == null ? Instant.now() : dataEnd).toEpochMilli();
            final AtomicLong ticks = new AtomicLong();
            this.snowflake = new SnowflakeIdGenerator(workerId, SnowflakeIdGenerator.EPOCH_MS, 0,
                    () -> baseMs + ticks.getAndIncrement(), 0L);
            try (Connection meta = DriverManager.getConnection(jdbcUrl, user, password)) {
                for (String table : counters.keySet()) {
                    String pk = table.contains("weight") ? "datauuid"
                            : ("zdata_trail_fitting".equals(table) ? "cid" : "big_id");
                    try {
                        schemas.put(table, TableSchema.load(meta, schema, table, pk));
                    } catch (SQLException e) {
                        LOG.warn("opt2 表结构加载失败，跳过该表: {} ({})", table, e.getMessage());
                    }
                }
            }
        }

        private void write(StateType type, Map<String, Object> payload) throws Exception {
            if (type == StateType.FEE_RECORD) {
                writeFeeFast(payload);
                return;
            }
            long captureMs = captureMsOf(type, payload);
            Opt2OdsMapper.Row row = type == StateType.BORDER_WEIGHING
                    ? ctx.mapper.map(type, payload, captureMs, ctx.extSchemas)
                    : ctx.mapper.mapLower(type, payload, captureMs, ctx.extSchemas);
            // 用真实雪花发号替代 Opt2OdsMapper 的毫秒哈希低 22 位确定性 id：
            // 千万级 COPY 无 ON CONFLICT 兜底，哈希碰撞会触发主键冲突并回滚整批事务。
            long uniqueBigId = snowflake.nextId();
            row.main.put("big_id", uniqueBigId);
            // 5000 万规模模拟数据满足生产唯一索引语义：混入行级唯一雪花号消除同秒自然键哈希碰撞
            if (row.main.get("datauuid") != null) {
                row.main.put("datauuid", java.util.UUID.nameUUIDFromBytes(
                        (String.valueOf(row.main.get("datauuid")) + "|" + uniqueBigId).getBytes(java.nio.charset.StandardCharsets.UTF_8)));
            }
            String mainTable = type.table();
            AtomicLong mainCounter = counters.get(mainTable);
            if (mainCounter == null) {
                return;
            }
            if (!reserve(mainCounter, targetOf(targets, mainTable))) {
                return;
            }
            String extTable = Opt2OdsMapper.extTableOf(type);
            AtomicLong extCounter = extTable == null ? null : counters.get(extTable);
            if (extCounter != null && !reserve(extCounter, targetOf(targets, extTable))) {
                mainCounter.decrementAndGet();
                return;
            }
            writeRow(mainTable, row.main);
            if (extCounter != null) {
                Map<String, Object> ext = Opt2ExtFiller.fill(extTable, uniqueBigId, row.main);
                if (row.ext != null) {
                    // 只覆盖非空值：buildExt 会为 ext 表每一列都 put（payload 没有的列是 null），
                    // 直接 putAll 会把 Opt2ExtFiller 已填好的列全部抹成 NULL
                    // （实测 enter_ext 只剩 tac、exit_ext 只剩 3 列非空）。
                    for (Map.Entry<String, Object> e : row.ext.entrySet()) {
                        if (e.getValue() != null) {
                            ext.put(e.getKey(), e.getValue());
                        }
                    }
                }
                ext.put("big_id", uniqueBigId);
                writeRow(extTable, ext);
            }
        }

        /**
         * 收费流水主表 + ext 表热路径：直接写复用 Payload，零 LinkedHashMap 分配。
         *
         * <p>与通用路径语义一致：先按行数上限占位，主/扩展表任一未占到位就回退；
         * ext 表所有 74 个业务列由 {@link Opt2ExtFiller} 全覆盖（批量造数 payload 不含
         * 这些 legacy 字段，buildExt 原本必返回 null）。</p>
         */
        private void writeFeeFast(Map<String, Object> payload) throws Exception {
            long uniqueBigId = snowflake.nextId();
            String mainTable = StateType.FEE_RECORD.table();
            AtomicLong mainCounter = counters.get(mainTable);
            if (mainCounter == null) {
                return;
            }
            if (!reserve(mainCounter, targetOf(targets, mainTable))) {
                return;
            }
            String extTable = Opt2OdsMapper.extTableOf(StateType.FEE_RECORD);
            AtomicLong extCounter = extTable == null ? null : counters.get(extTable);
            if (extCounter != null && !reserve(extCounter, targetOf(targets, extTable))) {
                mainCounter.decrementAndGet();
                return;
            }
            Payload mainPayload = fastMainPayload;
            if (mainPayload == null) {
                mainPayload = new Payload(mainTable);
                fastMainPayload = mainPayload;
            } else {
                mainPayload.reset();
            }
            mainPayload.put("big_id", uniqueBigId);
            ctx.mapper.mapFeeFields(payload, mainPayload);
            mainPayload.put("cid", java.util.UUID.nameUUIDFromBytes(
                    (String.valueOf(payload.get("cid")) + "|" + uniqueBigId).getBytes(java.nio.charset.StandardCharsets.UTF_8)));
            if (fastMainChannel == null) {
                fastMainChannel = openChannel(mainTable, schemas.get(mainTable));
                channels.put(mainTable, fastMainChannel);
            }
            fastMainChannel.write(mainPayload);
            if (extCounter != null) {
                Payload extPayload = fastExtPayload;
                if (extPayload == null) {
                    extPayload = new Payload(extTable);
                    fastExtPayload = extPayload;
                } else {
                    extPayload.reset();
                }
                Opt2ExtFiller.fillInto(extPayload, extTable, uniqueBigId, mainPayload);
                if (fastExtChannel == null) {
                    fastExtChannel = openChannel(extTable, schemas.get(extTable));
                    channels.put(extTable, fastExtChannel);
                }
                fastExtChannel.write(extPayload);
            }
        }

        private void writeRow(String table, Map<String, Object> values) throws Exception {
            Payload p = scratch.get(table);
            if (p == null) {
                p = new Payload(table);
                scratch.put(table, p);
            } else {
                p.reset();
            }
            for (Map.Entry<String, Object> e : values.entrySet()) {
                if (e.getValue() != null) {
                    p.put(e.getKey(), e.getValue());
                }
            }
            RowTarget channel = channels.get(table);
            if (channel == null) {
                channel = openChannel(table, schemas.get(table));
                channels.put(table, channel);
            }
            channel.write(p);
        }

        @Override
        public void close() throws Exception {
            Exception failure = null;
            for (RowTarget channel : channels.values()) {
                try {
                    channel.close();
                } catch (Exception e) {
                    if (failure == null) {
                        failure = e;
                    }
                }
            }
            channels.clear();
            if (failure != null) {
                throw failure;
            }
        }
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
        // 线程按「表」均分：每张待补的表并发写入，表内再按 perTable 并行。
        // 每张表的剩余行数按 slot 静态切分，各 slot 用自己的局部计数器与随机流，
        // 保证同 seed/并行度下补数结果逐行一致（68 号 §6 P1-4）。
        int perTable = Math.max(1, maxThreads / pending.size());
        int poolSize = perTable * pending.size();
        LOG.info("稀疏表补数启动：待补 {} 张，线程 {}（各表目标 {}）", pending.size(), poolSize, targets);
        ExecutorService pool = Executors.newFixedThreadPool(poolSize);
        List<Future<?>> futures = new ArrayList<Future<?>>();
        for (StateType type : pending) {
            final String table = type.table();
            final long remaining = Math.max(0L, targetOf(targets, table) - counters.get(table).get());
            for (int k = 0; k < perTable; k++) {
                final int slot = k;
                final long quota = remaining * (slot + 1) / perTable - remaining * slot / perTable;
                if (quota <= 0L) {
                    continue;
                }
                futures.add(pool.submit(() -> {
                    Map<String, Long> slotTargets = new LinkedHashMap<String, Long>();
                    slotTargets.put(table, quota);
                    Map<String, AtomicLong> slotCounters = new LinkedHashMap<String, AtomicLong>();
                    AtomicLong local = new AtomicLong();
                    slotCounters.put(table, local);
                    try {
                        fillSparseTable(type, network, slotTargets, slotCounters, quota, local, slot);
                    } catch (Exception e) {
                        throw new IllegalStateException("稀疏表补数失败: " + table, e);
                    } finally {
                        counters.get(table).addAndGet(local.get());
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

    private void fillSparseTable(StateType type, RoadNetwork network, Map<String, Long> targets,
                                 Map<String, AtomicLong> counters, long target, AtomicLong counter, int slot)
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
        if (opt2) {
            fillSparseTableOpt2(type, network, targets, counters, counter, slot);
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

    /** opt2 稀疏表补数：走与主循环相同的 Opt2RowWriter（主表 + ext 1:1）。 */
    private void fillSparseTableOpt2(StateType type, RoadNetwork network, Map<String, Long> targets,
                                     Map<String, AtomicLong> counters, AtomicLong counter, int slot)
            throws Exception {
        Random random = new Random(seed ^ (type.ordinal() * 0x9E3779B97F4A7C15L) ^ (slot * 0x2545F4914F6CDD1DL));
        EventFactory factory = new EventFactory();
        Instant end = dataEnd == null ? Instant.now().minusSeconds(12 * 3600L) : dataEnd;
        Instant start = end.minusSeconds(days * 86400L);
        long generated = 0L;
        long lastLog = System.currentTimeMillis();
        try (Opt2RowWriter ow = new Opt2RowWriter(opt2Context, counters, targets,
                200 + type.ordinal() * 16 + slot)) {
            while (counter.get() < targetOf(targets, type.table())) {
                Instant time = start.plusSeconds((long) (random.nextDouble() * days * 86400L));
                SimEvent event = sparseEvent(type, network, factory, random, time, end);
                if (event == null) {
                    continue;
                }
                long before = counter.get();
                ow.write(type, event.getPayload());
                if (counter.get() > before) {
                    generated++;
                } else {
                    break;
                }
                if (System.currentTimeMillis() - lastLog > 30000L) {
                    LOG.info("稀疏表(opt2) {} 已生成 {} 行（目标 {}）",
                            type.table(), counter.get(), targetOf(targets, type.table()));
                    lastLog = System.currentTimeMillis();
                }
            }
        }
        LOG.info("稀疏表补数完成(opt2): {} 新增 {} 行", type.table(), generated);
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
        return factory.singleEvent(type, plan, point, random, now);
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

    /** 与 EventFactory 完全一致的位置片段（用于自然键，不含前缀差异与随机量）。 */
    private String eventLocationKey(com.ruoyi.flink.simulator.gen.TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
                return "s:" + point.getToll().getCode() + "|in";
            case TOLL_EXIT:
                return "s:" + point.getToll().getCode() + "|out";
            case SERVICE:
                return "sv:" + point.getService().getCode();
            default:
                return "g:" + point.getGantry().getCode();
        }
    }

    /**
     * 编码后首点的 sourceKey 文本形态（收费三态 32hex、其余 uuid36），与实时链路 EnvelopeParser 一致。
     */
    private static String anchorUuidOf(TrailPointBinaryCodec.BinaryPoint point) {
        byte[] uuid = point.getUuid16();
        char[] hex = new char[uuid.length * 2];
        final char[] digits = "0123456789abcdef".toCharArray();
        for (int i = 0; i < uuid.length; i++) {
            int v = uuid[i] & 0xFF;
            hex[i * 2] = digits[v >>> 4];
            hex[i * 2 + 1] = digits[v & 0x0F];
        }
        String h = new String(hex);
        int idx = point.getState();
        if (idx == 0 || idx == 6 || idx == 7) {
            return h;
        }
        return h.substring(0, 8) + "-" + h.substring(8, 12) + "-" + h.substring(12, 16)
                + "-" + h.substring(16, 20) + "-" + h.substring(20);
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
