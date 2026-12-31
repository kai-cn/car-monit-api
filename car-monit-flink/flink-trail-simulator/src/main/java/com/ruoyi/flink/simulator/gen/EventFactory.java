/*
 * @description 原始流水工厂。按《车辆轨迹数据说明文档2》中 7 张 ODS 表的真实列名生成 payload，
 *              字段取值遵循业务约束（车牌颜色码与车牌颜色一致、轴数与车型一致、称重与限重自洽）。
 *              同一断面会同时产生「抓拍」与「计费交易」两类流水，这正是多源轨迹拼接要合并的对象。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.id.SnowflakeIdGenerator;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.time.FastTime;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Hashing;
import com.ruoyi.flink.common.util.UuidV7;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Random;

/**
 * 把行程计划展开成多源流水事件。
 */
public class EventFactory {

    /** 卡口计费交易覆盖率：并非每个门架都会产生 ETC 交易（部分为车牌识别计费）。 */
    private static final double FEE_RECORD_RATE = 0.78D;

    /**
     * 可疑逃费行程占比（环境变量 CAR_MONIT_SIM_SUSPICIOUS_RATE 控制，默认 0 不注入）：
     * 按「车牌 + 入口时间」确定性抽样，天然分布到路网各路段——
     * 模式 1 全程屏蔽门架交易；模式 2 部分门架无交易且部分交易少报轴数；模式 3 全交易但后半段少报轴数。
     */
    private static final double SUSPICIOUS_RATE = parseSuspiciousRate();

    private static double parseSuspiciousRate() {
        try {
            String v = System.getenv("CAR_MONIT_SIM_SUSPICIOUS_RATE");
            return v == null ? 0.0D : Math.max(0.0D, Math.min(1.0D, Double.parseDouble(v.trim())));
        } catch (Exception e) {
            return 0.0D;
        }
    }

    /** 省界抓拍覆盖率（按 车牌|门架|基准时间 哈希确定性抽样，便于轨迹侧复算同一判定）。 */
    private static final int PROV_CAPTURE_PCT = 95;

    /** fee_rate_version 码表原值（opt2_code_map 实测 4 条，含竖线文本无损映射）。 */
    private static final String[] RATE_VERSIONS = {
            "3620240718008|3620241204001",
            "3620241129001|3620241129001",
            "3620241216004|3620250928001",
            "3620241216004|3620251012001"
    };

    /** 省界称重覆盖率：货车必检，客车抽检。 */
    private static final double TRUCK_WEIGH_RATE = 0.85D;
    private static final double CAR_WEIGH_RATE = 0.15D;

    /**
     * 统一 ID 规范（18 号文档 §4.1）的 64 位雪花 big_id：2024 epoch + 10 位 worker_id +
     * 12 位序列，线程安全、同毫秒单调。多个造数线程共用同一静态生成器，保证 JVM 内唯一；
     * 跨 JVM 并行造数时请为每个进程设置不同的 CAR_MONIT_SNOWFLAKE_WORKER_ID（0..1023）。
     */
    private static final SnowflakeIdGenerator ID_GENERATOR = SnowflakeIdGenerator.fromConfig();

    /**
     * 流式模式：批量造数时每条流水被立即写进 COPY 缓冲，因此可以复用 payload 与事件壳，
     * 避免「每行一个 Payload(192 槽) + 一个 SimEvent」。2 亿行门架流水下这是数十 GB 的
     * 临时对象，实测能把 GC 停顿从墙钟 17% 降到 2% 以内。
     */
    private boolean streaming;

    private final java.util.Map<String, Payload> scratchPayloads =
            new java.util.HashMap<String, Payload>();

    private final java.util.ArrayDeque<SimEvent> eventPool = new java.util.ArrayDeque<SimEvent>();

    private EventSink currentSink;

    /** 造数批次内 now 是常量：loadtime 只格式化一次，避免每行一次时间格式化。 */
    private long loadTimeSecond = Long.MIN_VALUE;
    private String loadTimeText;

    /**
     * datauuid/guid 全部使用 RFC 9562 UUIDv7（高 48 位嵌入事件毫秒时间 + 毫秒内单调序列 +
     * 62 位线程随机）。相比旧「纳秒混合伪 UUID」，UUIDv7 时间有序、PG uuid 唯一索引插入
     * 局部性更好，且保证跨进程唯一；生成只用 SplittableRandom，开销与旧实现相当。
     */

    /** 流式消费回调。 */
    public interface EventSink {
        void accept(StateType type, Payload payload) throws Exception;
    }

    /**
     * 展开一次行程并把每条流水立刻交给 sink（不落列表、不保留引用）。
     *
     * <p>与 {@link #build(TripPlan, java.util.Random, java.time.Instant, java.util.Set)}
     * 使用同一套字段生成逻辑，区别只在于对象生命周期。</p>
     */
    public void buildStream(TripPlan plan, Random random, Instant now, java.util.Set<StateType> needed,
                            EventSink sink) throws Exception {
        streaming = true;
        currentSink = sink;
        try {
            buildInto(DISCARD, plan, random, now, needed);
        } finally {
            currentSink = null;
            streaming = false;
        }
    }

    /** 流式模式下事件不进列表：payload 在 {@link #base} 里被立即消费。 */
    private static final List<SimEvent> DISCARD = new java.util.AbstractList<SimEvent>() {
        @Override
        public boolean add(SimEvent event) {
            return true;
        }

        @Override
        public SimEvent get(int index) {
            throw new UnsupportedOperationException();
        }

        @Override
        public int size() {
            return 0;
        }
    };

    private Payload payload(StateType type) {
        if (!streaming) {
            return new Payload(type.table());
        }
        String table = type.table();
        Payload payload = scratchPayloads.get(table);
        if (payload == null) {
            payload = new Payload(table);
            scratchPayloads.put(table, payload);
        } else {
            payload.reset();
        }
        return payload;
    }

    private SimEvent obtainEvent() {
        if (!streaming) {
            return new SimEvent();
        }
        SimEvent event = eventPool.pollLast();
        return event == null ? new SimEvent() : event;
    }

    /**
     * 展开一次行程的全部流水。
     *
     * @param plan   行程计划
     * @param random 随机源
     * @param now    当前真实时间，用于计算 ingestTime
     */
    public List<SimEvent> build(TripPlan plan, Random random, Instant now) {
        return build(plan, random, now, null);
    }

    /**
     * 展开一次行程的流水，可裁剪掉已达标来源。
     *
     * <p>千万级造数时各表目标行数相同，但一次行程产生的门架/卡口点远多于出入口点。
     * 若门架表已达标仍继续构造 payload，90% 的 CPU 会浪费在最终被丢弃的对象上。
     * {@code needed} 为空表示不过滤。</p>
     *
     * @param needed 仍需写入的来源集合；null 表示全部
     */
    public List<SimEvent> build(TripPlan plan, Random random, Instant now, java.util.Set<StateType> needed) {
        List<SimEvent> events = new ArrayList<SimEvent>();
        buildInto(events, plan, random, now, needed);
        return events;
    }

    private void buildInto(List<SimEvent> events, TripPlan plan, Random random, Instant now,
                           java.util.Set<StateType> needed) {
        for (TripPoint point : plan.getPoints()) {
            buildPointInternal(events, plan, point, random, now, needed);
        }
    }

    /**
     * 只展开一个行程点产生的全部流水（供实时节拍器按门架到达时刻逐点生成，避免一次性构造整趟行程的 payload 常驻内存）。
     */
    public List<SimEvent> buildPoint(TripPlan plan, TripPoint point, Random random, Instant now) {
        List<SimEvent> events = new ArrayList<SimEvent>();
        buildPointInternal(events, plan, point, random, now, null);
        return events;
    }

    private void buildPointInternal(List<SimEvent> events, TripPlan plan, TripPoint point,
                                    Random random, Instant now, java.util.Set<StateType> needed) {
        if (point == null || point.getTime() == null) {
            return;
        }
        switch (point.getKind()) {
            case TOLL_ENTRY:
                if (need(needed, StateType.FEE_STATION_ENTER)) {
                    addStationEnter(events, plan, point, random, now);
                }
                if (need(needed, StateType.STATION_CAPTURE)) {
                    addStationCapture(events, plan, point, random, now, true);
                }
                break;
            case TOLL_EXIT:
                if (need(needed, StateType.FEE_STATION_EXIT)) {
                    addStationExit(events, plan, point, random, now);
                }
                if (need(needed, StateType.STATION_CAPTURE)) {
                    addStationCapture(events, plan, point, random, now, false);
                }
                break;
            case SERVICE:
                if (point.isCaptured() && need(needed, StateType.SERVICE_AREA_CAPTURE)) {
                    addServiceArea(events, plan, point, random, now);
                }
                break;
            case BORDER:
                if (need(needed, StateType.GANTRY_CAPTURE)) {
                    addGantryCapture(events, plan, point, random, now);
                }
                if (need(needed, StateType.FEE_RECORD)) {
                    emitSuspiciousAwareFee(events, plan, point, random, now);
                }
                if (need(needed, StateType.PROV_CAPTURE)
                        && provCaptured(plan.getVehicle().getPlateCore(), point.getGantry().getCode(), point.getTime())) {
                    addProvCapture(events, plan, point, random, now);
                }
                if (need(needed, StateType.BORDER_WEIGHING) && weighSampled(plan, point)) {
                    addBorderWeighing(events, plan, point, random, now);
                }
                break;
            case GANTRY:
            default:
                if (point.isCaptured() && need(needed, StateType.GANTRY_CAPTURE)) {
                    addGantryCapture(events, plan, point, random, now);
                }
                if (need(needed, StateType.FEE_RECORD)) {
                    emitSuspiciousAwareFee(events, plan, point, random, now);
                }
                break;
        }
    }

    /**
     * 按确定性判定产出计费交易：是否产出由 {@link #feeRecordEmitted} 决定（轨迹点构造共用同一判定），
     * 本方法只负责决定「少报轴数」与字段填充，不再消费随机数做抽样。
     */
    private void emitSuspiciousAwareFee(List<SimEvent> events, TripPlan plan, TripPoint point,
                                        Random random, Instant now) {
        if (!feeRecordEmitted(plan, point)) {
            return;
        }
        int mode = suspiciousMode(plan);
        int pointHash = pointHashOf(point);
        int axle = plan.getVehicle().getAxleCount();
        int declaredAxle = axle;
        if (mode == 2 && pointHash % 3 == 0 && axle > 2) {
            declaredAxle = Math.max(2, axle - 2);
        } else if (mode == 3 && pointHash % 100 >= 50 && axle >= 4) {
            declaredAxle = axle - 2;
        }
        addFeeRecord(events, plan, point, random, now, declaredAxle);
    }

    private int suspiciousModeForTrip(TripPlan plan) {
        return suspiciousMode(plan);
    }

    /** 行程级可疑模式（0 正常 / 1 屏蔽 / 2 部分屏蔽+少轴 / 3 后半段少轴），按车牌+入口时间确定性抽样。 */
    public static int suspiciousMode(TripPlan plan) {
        if (SUSPICIOUS_RATE <= 0.0D) {
            return 0;
        }
        String plate = plan.getVehicle().getPlateCore();
        Instant entry = plan.getEntryTime();
        long seed = plate.hashCode() * 1000003L + (entry == null ? 0L : entry.getEpochSecond());
        double u = ((seed >>> 11) & 0x7fffffffL) % 10000L / 10000.0D;
        if (u >= SUSPICIOUS_RATE) {
            return 0;
        }
        int m = (int) Math.floorMod(seed >>> 8, 100L);
        if (m < 45) {
            return 1;
        }
        if (m < 80 || plan.getVehicle().getAxleCount() < 4) {
            return 2;
        }
        return 3;
    }

    private boolean need(java.util.Set<StateType> needed, StateType type) {
        return needed == null || needed.contains(type);
    }

    /**
     * 事件自然键（67/68 号标识契约）：只由业务内容（来源类型 + 车牌 + 位置 + 行程点基准时间）构成，
     * 不含雪花 big_id / 随机抖动秒 / 入库时间，因此重放、重灌同一事件集得到逐字节相同的标识。
     * <p>基准时间取 {@code TripPoint#getTime()} 而不是加了随机抖动的落库时间：轨迹点侧同样
     * 只能看到行程点基准时间，两边按同一 key 推导才能保证「轨迹点 pointUuid == 流水业务键」。</p>
     */
    /**
     * 省界抓拍是否发生：按 车牌|门架编码|基准时间 哈希确定性抽样（95%），
     * 与轨迹点构造共用同一判定，保证「轨迹点必有对应流水」。
     */
    public static boolean provCaptured(String plateKey, String gantryCode, Instant time) {
        String key = plateKey + "|" + gantryCode + "|" + time.getEpochSecond();
        return Math.floorMod(key.hashCode(), 100) < PROV_CAPTURE_PCT;
    }

    /** 行程点内容哈希（不含随机量），用于门架交易/称重的确定性抽样。 */
    private static int pointHashOf(TripPoint point) {
        return (int) ((point.getTime().getEpochSecond()
                ^ (point.getGantry().getCode().hashCode() * 31L)) & 0x7fffffffL);
    }

    /**
     * 确定性 [0,1) 抽样值：由「盐 + 车牌 + 门架 + 基准时间」哈希得到。
     *
     * <p>用内容哈希取代 {@code random.nextDouble()}，使「轨迹点是否构造」与「流水是否产生」
     * 用同一判定，重放/多线程下完全可复现，且不会出现「轨迹点有、流水无」的缺口。</p>
     */
    public static double deterministicUnit(String salt, String plateKey, TripPoint point) {
        String key = salt + "|" + plateKey + "|" + point.getGantry().getCode()
                + "|" + point.getTime().getEpochSecond();
        return Math.floorMod(key.hashCode(), 10000) / 10000.0D;
    }

    /**
     * 该行程点是否产生门架计费交易（FeeRecord）。
     *
     * <p>与 {@link #buildPointInternal} 的判定完全一致：轨迹侧构造 FeeRecord 点前也调用本方法，
     * 保证 8 类轨迹点与 8 张流水表 1:1 对齐（68 号 §6 P1-5）。</p>
     */
    public static boolean feeRecordEmitted(TripPlan plan, TripPoint point) {
        int mode = suspiciousMode(plan);
        if (mode == 1) {
            return false; // 全程屏蔽：只产生牌识抓拍，不产生门架交易
        }
        if (mode == 2) {
            // 部分屏蔽 + 少轴：仅 40% 门架出交易
            return pointHashOf(point) % 100 < 40;
        }
        double rate = point.getKind() == TripPoint.Kind.BORDER ? 1.0D : FEE_RECORD_RATE;
        return deterministicUnit("fee", plan.getVehicle().getPlateCore(), point) < rate;
    }

    /** 该省界点是否产生称重流水（货车必检 85%、客车抽检 15%），确定性抽样。 */
    public static boolean weighSampled(TripPlan plan, TripPoint point) {
        double rate = plan.getVehicle().getCategory() == VehicleProfile.Category.HEAVY_TRUCK
                || plan.getVehicle().getCategory() == VehicleProfile.Category.LIGHT_TRUCK
                ? TRUCK_WEIGH_RATE : CAR_WEIGH_RATE;
        return deterministicUnit("weigh", plan.getVehicle().getPlateCore(), point) < rate;
    }

    /** terminaltransno：由业务自然键派生的 8 位十六进制，替代雪花低位（后者跨运行不稳定）。 */
    private static String terminalTransNo(String key) {
        return Hashing.md5Hex(key).substring(0, 8).toUpperCase();
    }

    private static String naturalKey(StateType type, String plateKey, String location, Instant time) {
        return type.code() + "|" + plateKey + "|" + location + "|" + FastTime.dbTime(time);
    }

    /** 抓拍五表 datauuid：确定性 UUIDv7（高 48 位仍为事件毫秒，低位由内容种子哈希得到）。 */
    private static String stableDataUuid(StateType type, String plateKey, String location, Instant time) {
        return UuidV7.fromSeed(time.toEpochMilli(), naturalKey(type, plateKey, location, time)).toString();
    }

    /** 收费三表 cid：32 位小写 md5（与 legacy cid 同形态，PG uuid 可直接 cast，重放稳定）。 */
    private static String stableCid(StateType type, String plateKey, String location, Instant time) {
        return Hashing.md5Hex(naturalKey(type, plateKey, location, time));
    }

    private void addGantryCapture(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.Gantry gantry = point.getGantry();
        VehicleProfile vehicle = plan.getVehicle();
        long bigId = nextId();
        Instant time = point.getTime().plusSeconds(random.nextInt(2));
        String dataUuid = stableDataUuid(StateType.GANTRY_CAPTURE, vehicle.getPlateCore(),
                "g:" + gantry.getCode(), point.getTime());
        Payload p = payload(StateType.GANTRY_CAPTURE);
        p.put("big_id", String.valueOf(bigId));
        p.put("datasource", "ZdTrails:GantryCapture");
        p.put("cameratype", "GantryHuawei");
        p.put("deviceid", gantry.getCode() + "TAG" + (gantry.getDirection() == 0 ? "81" : "82"));
        p.put("gantrycode", gantry.getCode());
        p.put("gantryname", gantry.getName());
        p.put("roadcode", gantry.getRoadCode());
        p.put("roadname", gantry.getRoadName());
        p.put("sectioncode", gantry.getSectionCode());
        p.put("sectionname", gantry.getSectionName());
        p.put("tollcode", gantry.getTollCode() == null ? "" : gantry.getTollCode());
        p.put("tollname", gantry.getTollName() == null ? "" : gantry.getTollName());
        p.put("orgcode", gantry.getOrgCode());
        p.put("orgname", gantry.getOrgName());
        p.put("hexcode", gantry.getHexCode());
        p.put("direction", gantry.getDirection());
        p.put("pileno", gantry.getPileNo());
        p.put("lon", gantry.getLon());
        p.put("lat", gantry.getLat());
        p.put("deviceip", gantry.getIp());
        p.put("siteid", gantry.getSeq());
        p.put("laneid", point.getLane());
        p.put("snapshottimeunix", time.getEpochSecond());
        p.put("snapshottime", FastTime.dbTime(time));
        p.put("receivedtimeunix", time.plusSeconds(2).getEpochSecond());
        p.put("receivedtime", FastTime.dbTime(time.plusSeconds(2)));
        p.put("platenumber", vehicle.getPlateNumber());
        p.put("platecolor", vehicle.getPlateColor());
        p.put("platecolorcode", vehicle.getPlateColorCode());
        p.put("platetype", vehicle.getPlateType());
        p.put("platetypecode", vehicle.getPlateTypeCode());
        p.put("plateconfidence", 90 + random.nextInt(10));
        p.put("carbrand", vehicle.getBrand());
        p.put("carcolor", vehicle.getColor());
        p.put("carcolorcode", vehicle.getColorCode());
        p.put("cartype", vehicle.getVehicleTypeName());
        p.put("cartypecode", vehicle.getVehicleTypeCode());
        p.put("cardirection", gantry.getDirection() == 0 ? "上行" : "下行");
        p.put("snappicturepath", picture("GantryHuawei", gantry.getIp(), time));
        p.put("loadtime", loadTime(now));
        p.put("gradelevel", 1);
        p.put("datauuid", dataUuid);
        p.put("reserve3", null);

        SimEvent event = base(StateType.GANTRY_CAPTURE, dataUuid, p, time, now);
        event.setPointUuid(dataUuid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode(gantryLocationCode(gantry));
        events.add(event);
    }

    private void addFeeRecord(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        addFeeRecord(events, plan, point, random, now, plan.getVehicle().getAxleCount());
    }

    private void addFeeRecord(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now, int declaredAxleCount) {
        RoadNetwork.Gantry gantry = point.getGantry();
        VehicleProfile vehicle = plan.getVehicle();
        Instant time = point.getTime().plusSeconds(1 + random.nextInt(3));
        String bigId = String.valueOf(nextId());
        double fee = Math.round(plan.getDistanceKm() * random.nextDouble() * 0.45D * 100D) / 100D;
        String cid = stableCid(StateType.FEE_RECORD, vehicle.getPlateCore(), "g:" + gantry.getCode(),
                point.getTime());
        Payload p = payload(StateType.FEE_RECORD);
        p.put("big_id", bigId);
        p.put("gantryid", gantry.getCode());
        p.put("gantryhex", gantry.getHexCode());
        // 设备坐标随消息携带：字典解析失败时仍可绘制轨迹点（EV-07 坐标兜底）
        p.put("lon", gantry.getLon());
        p.put("lat", gantry.getLat());
        p.put("gantrytype", "1");
        p.put("gantryordernum", gantry.getSeq());
        p.put("transtime", FastTime.dbTime(time));
        p.put("vehicleplate", vehicle.getPlateCore() + "_" + vehicle.getPlateColorCode());
        p.put("entime", FastTime.dbTime(plan.getEntryTime()));
        // 入口车道号：legacy 为两位数字串（"01"/"03"），mapper 用 i16 严格解析，带字母会全 NULL
        p.put("entolllaneid", String.format("%02d", 1 + random.nextInt(6)));
        p.put("entollstationhex", plan.getEntryToll().getCode());
        p.put("enlanetype", "01"); // 入口车道类型（hex 两位，与 legacy enlanetype 一致）
        p.put("loadtime", loadTime(now));
        p.put("gradelevel", 1);
        // cid：32 位小写 md5，由业务内容（来源/车牌/门架/交易时间）确定性派生，重放一致；
        // 同时作为该收费流水的 pointUuid（67 号契约：收费三表 pointUuid=cid，不再取 big_id）。
        p.put("cid", cid);
        p.put("fee", fee);
        p.put("payfee", fee);
        p.put("discountfee", 0);
        p.put("feemileage", Math.round(plan.getDistanceKm() * 100D) / 100D);
        p.put("mediatype", "1"); // 1=OBU（数值编码，Opt2OdsMapper.i16 可解析；旧值 "OBU" 导致 media_type 全 NULL）
        p.put("tradetype", "1");
        p.put("transtype", "1");
        p.put("servicetype", "1");
        p.put("passid", "P" + bigId);
        p.put("tradeid", "T" + bigId);
        p.put("axlecount", declaredAxleCount);
        p.put("totalweight", vehicle.getWeightKg());
        p.put("obuvehicleplate", vehicle.getPlateCore());
        p.put("obuvehicletype", String.valueOf(vehicle.getVehicleClass()));
        p.put("obuvehicleplate", vehicle.getPlateCore());
        p.put("feevehicletype", String.valueOf(vehicle.getVehicleClass()));
        p.put("vehicleclass", vehicle.getVehicleClass());
        p.put("vehicletype", vehicle.getVehicleTypeCode());
        p.put("cpuvehicleplate", vehicle.getPlateCore());
        p.put("cpuvehicletype", String.valueOf(vehicle.getVehicleClass()));
        p.put("obuid", vehicle.getObuId());
        p.put("obusn", vehicle.getObuSn());
        p.put("obumac", vehicle.getMacAddress());
        p.put("receivetime", FastTime.dbTime(time.plusSeconds(2)));
        p.put("stationdbtime", FastTime.dbTime(time.plusSeconds(2)));
        p.put("stationdealtime", FastTime.dbTime(time.plusSeconds(1)));
        p.put("stationmatchtime", FastTime.dbTime(time.plusSeconds(1)));
        p.put("stationvalidtime", FastTime.dbTime(time.plusSeconds(2)));
        p.put("lastgantrytime", FastTime.dbTime(time.minusSeconds(600)));
        p.put("obulastgantrytime", FastTime.dbTime(time.minusSeconds(600)));
        p.put("hourbatchno", FastTime.hourBatch(time.getEpochSecond()));
        p.put("pathfitflag", "1");
        p.put("matchstatus", "1");
        p.put("dealstatus", "1");
        p.put("passstate", "1");
        p.put("obupassstate", "1");
        p.put("traderesult", "1");
        p.put("obutraderesult", "1");
        p.put("ratefitcount", 1);
        // 费率版本取 opt2_code_map(fee_rate_version) 里真实存在的 4 个原值之一；
        // 旧值 "2025.1" 不在码表 → rate_version 全 NULL（legacy 1016 行 100% 命中码表）
        p.put("rateversion", RATE_VERSIONS[random.nextInt(RATE_VERSIONS.length)]);
        p.put("transfee", fee);
        p.put("terminalno", vehicle.getTerminalNo());
        p.put("terminaltransno", terminalTransNo(cid));
        p.put("params", "{}");

        SimEvent event = base(StateType.FEE_RECORD, cid, p, time, now);
        event.setPointUuid(cid);
        event.setPlateRaw(vehicle.getPlateCore() + "_" + vehicle.getPlateColorCode());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode("gantry:" + gantry.getCode());
        events.add(event);
    }

    private void addProvCapture(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.Gantry gantry = point.getGantry();
        VehicleProfile vehicle = plan.getVehicle();
        long bigId = nextId();
        Instant head = point.getTime().plusSeconds(random.nextInt(2));
        String key = naturalKey(StateType.PROV_CAPTURE, vehicle.getPlateCore(), "g:" + gantry.getCode(),
                point.getTime());
        String dataUuid = UuidV7.fromSeed(point.getTime().toEpochMilli(), key).toString();
        String guid = UuidV7.fromSeed(point.getTime().toEpochMilli(), "guid|" + key).toString();
        Payload p = payload(StateType.PROV_CAPTURE);
        // big_id 必须写字符串：契约在 sourceKey 推导时对 >=1e16 的数字走 double 格式化，
        // 写成数字会得到四舍五入后的 key（…600），与信封 sourceKey 不一致 → E006 拒收。
        p.put("big_id", String.valueOf(bigId));
        p.put("deviceip", gantry.getIp());
        p.put("lon", gantry.getLon());
        p.put("lat", gantry.getLat());
        p.put("headcapturetimeunix", head.getEpochSecond());
        p.put("headcapturetime", FastTime.dbTime(head));
        p.put("sidecapturetimeunix", head.plusSeconds(1).getEpochSecond());
        p.put("sidecapturetime", FastTime.dbTime(head.plusSeconds(1)));
        p.put("tailcapturetimeunix", head.plusSeconds(2).getEpochSecond());
        p.put("tailcapturetime", FastTime.dbTime(head.plusSeconds(2)));
        p.put("platenumber", vehicle.getPlateNumber());
        p.put("tailplatenumber", vehicle.getPlateNumber());
        p.put("platecolor", vehicle.getPlateColor());
        p.put("platecolorcode", vehicle.getPlateColorCode());
        p.put("tailplatecolor", vehicle.getPlateColor());
        p.put("tailplatecolorcode", vehicle.getPlateColorCode());
        p.put("gantryid", gantry.getCode());
        p.put("devicecode", gantry.getCode() + "PC");
        p.put("siteid", gantry.getSeq());
        p.put("speed", String.valueOf(point.getSpeedKmh()));
        p.put("cartype", vehicle.getVehicleTypeName());
        p.put("carmodels", vehicle.getVehicleTypeName());
        p.put("carmodelscode", vehicle.getVehicleTypeCode());
        p.put("carclass", String.valueOf(vehicle.getVehicleClass()));
        p.put("axlecount", vehicle.getAxleCount());
        p.put("axletype", axleType(vehicle.getAxleCount()));
        p.put("carweight", vehicle.getWeightKg() / 100);
        p.put("carlength", vehicle.getLengthMm() / 10);
        p.put("carhight", vehicle.getHeightMm() / 10);
        p.put("wheelbase", 2600 + random.nextInt(1200));
        p.put("wheelcount", vehicle.getAxleCount() * 2);
        p.put("headlanecode", point.getLane());
        p.put("taillanecode", point.getLane());
        p.put("sidelanecode", point.getLane());
        p.put("headdrivingdirection", gantry.getDirection() == 0 ? "上行" : "下行");
        p.put("sidedrivingdirection", gantry.getDirection() == 0 ? "上行" : "下行");
        p.put("headdrivingdirectioncode", gantry.getDirection());
        p.put("sidedrivingdirectioncode", gantry.getDirection());
        p.put("datasource", "ZdTrails:ProvCapture");
        p.put("resulttype", "视频流");
        p.put("cover", "正常");
        // env_state 码表（opt2_code_map）实测只有 "其他" 一个原值，legacy 356/356 也是 "其他"；
        // 旧值 "白天" 查不到码表 → env_state 全 NULL
        p.put("envstate", "其他");
        p.put("specialvehicle", 1); // legacy 356/356 = 1
        p.put("headscenetypecode", 0); // legacy 356/356 = 0
        p.put("sidescenetypecode", 0); // legacy 356/356 = 0
        p.put("averageauthoritative", 90);
        p.put("firstauthoritative", 92);
        p.put("uploadtimeunix", head.plusSeconds(5).getEpochSecond());
        p.put("uploadtime", FastTime.dbTime(head.plusSeconds(5)));
        p.put("loadtime", loadTime(now));
        p.put("gradelevel", 1);
        p.put("guid", guid);
        p.put("datauuid", dataUuid);
        p.put("headimage", picture("ProvCapture", gantry.getIp(), head));
        p.put("plateimage", picture("ProvCapturePlate", gantry.getIp(), head));
        if (random.nextInt(100) < 1) {
            // legacy 356 行仅 3 行有车身图，保持低频
            p.put("sideimage", picture("ProvCaptureSide", gantry.getIp(), head));
        }

        SimEvent event = base(StateType.PROV_CAPTURE, dataUuid, p, head, now);
        event.setPointUuid(dataUuid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode("gantryid:" + gantry.getCode());
        events.add(event);
    }

    private void addBorderWeighing(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.Gantry gantry = point.getGantry();
        VehicleProfile vehicle = plan.getVehicle();
        Instant time = point.getTime().plusSeconds(random.nextInt(3));
        int overWeight = Math.max(0, vehicle.getWeightKg() - vehicle.getLimitWeightKg());
        String dataUuid = stableDataUuid(StateType.BORDER_WEIGHING, vehicle.getPlateCore(),
                "g:" + gantry.getCode(), point.getTime());
        Payload p = payload(StateType.BORDER_WEIGHING);
        p.put("dataSource", "ZdTrails:BorderWeighing");
        p.put("dataType", "weigh");
        p.put("plateNo", vehicle.getPlateNumber());
        p.put("siteId", String.valueOf(gantry.getSeq()));
        p.put("location", gantry.getBorderName() == null ? gantry.getName() : gantry.getBorderName());
        p.put("driveNo", point.getLane());
        p.put("plateColor", vehicle.getPlateColor());
        p.put("plateColorCode", String.valueOf(vehicle.getPlateColorCode()));
        p.put("plateType", vehicle.getPlateType());
        p.put("plateTypeCode", String.valueOf(vehicle.getPlateTypeCode()));
        p.put("vehicleColor", vehicle.getColor());
        p.put("vehicleColorCode", "Z");
        p.put("vehicleType", vehicle.getVehicleTypeName());
        // vehicle_type 码表（opt2_code_map）实测只有 X99（其他）一个原值，legacy 300/300 行也都是 X99；
        // 写 "X9"/"X31" 查不到码表 → vehicle_type 全 NULL
        p.put("vehicleTypeCode", "X99");
        p.put("vehicleSpeed", point.getSpeedKmh());
        p.put("isOverweight", overWeight > 0 ? 1 : 0);
        p.put("axleNum", vehicle.getAxleCount());
        p.put("overWeight", overWeight);
        p.put("vehicleWeight", vehicle.getWeightKg());
        p.put("limitWeight", vehicle.getLimitWeightKg());
        p.put("checkTimeUnix", time.getEpochSecond());
        p.put("checkTime", FastTime.dbTime(time));
        // deviceip 不是称重表的持久化列，但 IoTDA 信封用它做位置解析，必须随消息携带
        p.put("deviceip", gantry.getIp());
        p.put("lon", gantry.getLon());
        p.put("lat", gantry.getLat());
        p.put("axleModel", vehicle.getAxleCount() == 2 ? 12 : 125);
        // 与 legacy loadRate 契约一致：payload 里是「比例」而不是百分数（0.1556 = 15.56%），
        // 落库 Opt2OdsMapper 会 ×10000 存为 smallint（0.01% 单位）。此前除以 100 多放大 100 倍。
        p.put("loadRate", overWeight > 0
                ? String.valueOf(Math.round(overWeight * 10000D / vehicle.getLimitWeightKg()) / 10000D) : "0");
        p.put("axleArray", axleArray(vehicle, point.getSpeedKmh()));
        p.put("weighingImagesArry", weighingImages(gantry.getIp(), time));
        p.put("load_time", loadTime(now));
        p.put("grade_level", 1);
        p.put("datauuid", dataUuid);

        SimEvent event = base(StateType.BORDER_WEIGHING, dataUuid, p, time, now);
        event.setPointUuid(dataUuid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode("bwlocation:" + gantry.getCode());
        events.add(event);
    }

    private void addStationCapture(List<SimEvent> events, TripPlan plan, TripPoint point,
                                   Random random, Instant now, boolean entry) {
        RoadNetwork.TollStation toll = point.getToll();
        VehicleProfile vehicle = plan.getVehicle();
        Instant time = point.getTime().plusSeconds(random.nextInt(3));
        long bigId = nextId();
        String dataUuid = stableDataUuid(StateType.STATION_CAPTURE, vehicle.getPlateCore(),
                "s:" + toll.getCode() + (entry ? "|in" : "|out"), point.getTime());
        Payload p = payload(StateType.STATION_CAPTURE);
        p.put("big_id", String.valueOf(bigId));
        p.put("datasource", "ZdTrails:StationCapture");
        p.put("cameratype", "StationCapture");
        p.put("deviceid", "00000000");
        p.put("deviceip", toll.getIp());
        p.put("lon", toll.getLon());
        p.put("lat", toll.getLat());
        p.put("tollcode", toll.getCode());
        p.put("tollname", toll.getName());
        p.put("orgcode", Long.parseLong(toll.getOrgCode()));
        p.put("siteid", toll.getSeq());
        p.put("laneid", 1 + random.nextInt(4));
        p.put("snapshottimeunix", time.getEpochSecond());
        p.put("snapshottime", FastTime.dbTime(time));
        p.put("receivedtimeunix", time.plusSeconds(3).getEpochSecond());
        p.put("receivedtime", FastTime.dbTime(time.plusSeconds(3)));
        p.put("platenumber", vehicle.getPlateNumber());
        p.put("platecolorcode", vehicle.getPlateColorCode());
        p.put("platecolor", vehicle.getPlateColor());
        p.put("platetypecode", vehicle.getPlateTypeCode());
        p.put("platetype", vehicle.getPlateType());
        p.put("plateconfidence", 88 + random.nextInt(12));
        p.put("carbrand", vehicle.getBrand());
        p.put("carcolorcode", vehicle.getColorCode());
        p.put("carcolor", vehicle.getColor());
        p.put("cartypecode", vehicle.getVehicleTypeCode());
        p.put("cartype", vehicle.getVehicleTypeName());
        p.put("cardirectioncode", entry ? 1 : 0);
        p.put("cardirection", entry ? "入口" : "出口");
        p.put("snappicturepath", picture("StationCapture", toll.getIp(), time));
        p.put("loadtime", loadTime(now));
        p.put("gradelevel", 1);
        p.put("datauuid", dataUuid);
        p.put("maindirection", entry ? "1" : "0");
        p.put("maindirectionname", entry ? "入口" : "出口");

        SimEvent event = base(StateType.STATION_CAPTURE, dataUuid, p, time, now);
        event.setPointUuid(dataUuid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode(stationLocationCode(toll));
        event.setDirection(entry);
        events.add(event);
    }

    private void addStationEnter(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.TollStation toll = point.getToll();
        VehicleProfile vehicle = plan.getVehicle();
        long bigId = nextId();
        String id = "E" + bigId;
        String cid = stableCid(StateType.FEE_STATION_ENTER, vehicle.getPlateCore(),
                "s:" + toll.getCode() + "|in", point.getTime());
        Payload p = payload(StateType.FEE_STATION_ENTER);
        p.put("big_id", String.valueOf(bigId));
        p.put("id", id);
        p.put("passid", "P" + id);
        p.put("lon", toll.getLon());
        p.put("lat", toll.getLat());
        p.put("entime", FastTime.dbTime(point.getTime()));
        p.put("entolllaneid", "L" + (1 + random.nextInt(6)));
        p.put("entolllanehex", toll.getCode() + "01");
        p.put("entollstationid", toll.getCode());
        p.put("entollstationname", toll.getName());
        p.put("identifyvehicleid", vehicle.getPlateNumber());
        p.put("vehicleid", vehicle.getPlateNumber());
        p.put("vehicleclass", String.valueOf(vehicle.getVehicleClass()));
        p.put("vehicletype", String.valueOf(vehicle.getVehicleTypeCode()));
        p.put("envehicleclass", vehicle.getVehicleClass());
        p.put("envehicleid", vehicle.getPlateNumber());
        p.put("envehicletype", vehicle.getVehicleTypeCode());
        p.put("enaxlecount", vehicle.getAxleCount());
        p.put("enweight", vehicle.getWeightKg());
        p.put("axlecount", vehicle.getAxleCount());
        p.put("mediatype", "2"); // 2=ETC（数值编码，与 fee 的 1=OBU 一致）
        // lane_type/oper_id 为 smallint/int 列：legacy 取值为 "1"/"3"/"7" 与 1000003；
        // 旧值 "入口"/"OP1234" 无法数值化 → 两列全 NULL
        p.put("lanetype", random.nextBoolean() ? "1" : "3");
        p.put("transfee", 0);
        p.put("transtype", "1");
        p.put("operid", String.valueOf(1000000 + random.nextInt(100000)));
        p.put("shift", "1");
        p.put("receivetime", FastTime.dbTime(point.getTime().plusSeconds(2)));
        p.put("load_time", loadTime(now));
        p.put("grade_level", "1");
        p.put("cid", cid);
        p.put("terminalno", vehicle.getTerminalNo());
        p.put("terminaltransno", terminalTransNo(cid));
        p.put("tac", vehicle.getTac());

        SimEvent event = base(StateType.FEE_STATION_ENTER, cid, p, point.getTime(), now);
        event.setPointUuid(cid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode("station:" + toll.getCode());
        event.setDirection(Boolean.TRUE);
        events.add(event);
    }

    private void addStationExit(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.TollStation toll = point.getToll();
        RoadNetwork.TollStation entryToll = plan.getEntryToll();
        VehicleProfile vehicle = plan.getVehicle();
        long bigId = nextId();
        String id = "X" + bigId;
        String cid = stableCid(StateType.FEE_STATION_EXIT, vehicle.getPlateCore(),
                "s:" + toll.getCode() + "|out", point.getTime());
        Payload p = payload(StateType.FEE_STATION_EXIT);
        p.put("big_id", String.valueOf(bigId));
        p.put("id", id);
        p.put("passid", "P" + id);
        p.put("entime", FastTime.dbTime(plan.getEntryTime()));
        p.put("entolllaneid", "L1");
        p.put("entollstationid", entryToll.getCode());
        p.put("entollstationname", entryToll.getName());
        p.put("entollstationhex", entryToll.getCode());
        p.put("envehicleid", vehicle.getPlateNumber());
        p.put("envehicleclass", vehicle.getVehicleClass());
        p.put("envehicletype", vehicle.getVehicleTypeCode());
        p.put("enaxlecount", vehicle.getAxleCount());
        p.put("enweight", vehicle.getWeightKg());
        p.put("lon", toll.getLon());
        p.put("lat", toll.getLat());
        p.put("extime", FastTime.dbTime(point.getTime()));
        p.put("extolllaneid", "L" + (1 + random.nextInt(6)));
        p.put("extollstationid", toll.getCode());
        p.put("extollstationname", toll.getName());
        p.put("exvehicleid", vehicle.getPlateNumber());
        p.put("exvehicleclass", vehicle.getVehicleClass());
        p.put("exvehicletype", vehicle.getVehicleTypeCode());
        p.put("exweight", vehicle.getWeightKg());
        p.put("identifyvehicleid", vehicle.getPlateNumber());
        p.put("axlecount", vehicle.getAxleCount());
        p.put("fee", (int) Math.round(plan.getFeeYuan()));
        p.put("payfee", (int) Math.round(plan.getFeeYuan()));
        p.put("transfee", (int) Math.round(plan.getFeeYuan()));
        p.put("discountfee", 0);
        p.put("feemileage", (int) Math.round(plan.getDistanceKm()));
        p.put("feerate", 0.45D);
        p.put("mediatype", "2"); // 2=ETC（数值编码，与 fee 的 1=OBU 一致）
        p.put("lanetype", "1");
        p.put("transtype", "1");
        p.put("transpaytype", "1");
        p.put("operid", String.valueOf(1000000 + random.nextInt(100000)));
        p.put("shift", "1");
        p.put("receivetime", FastTime.dbTime(point.getTime().plusSeconds(2)));
        p.put("load_time", loadTime(now));
        p.put("grade_level", "1");
        p.put("cid", cid);
        p.put("terminalno", vehicle.getTerminalNo());
        p.put("terminaltransno", terminalTransNo(cid));
        p.put("tac", vehicle.getTac());
        p.put("obusn", vehicle.getObuSn());
        p.put("obuid", vehicle.getObuSn());
        p.put("provincecount", 1);
        p.put("provtranscount", 1);
        p.put("splitprovince", "[]");

        SimEvent event = base(StateType.FEE_STATION_EXIT, cid, p, point.getTime(), now);
        event.setPointUuid(cid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode("station:" + toll.getCode());
        event.setDirection(Boolean.FALSE);
        events.add(event);
    }

    private void addServiceArea(List<SimEvent> events, TripPlan plan, TripPoint point, Random random, Instant now) {
        RoadNetwork.ServiceArea service = point.getService();
        VehicleProfile vehicle = plan.getVehicle();
        long bigId = nextId();
        String dataUuid = stableDataUuid(StateType.SERVICE_AREA_CAPTURE, vehicle.getPlateCore(),
                "sv:" + service.getCode(), point.getTime());
        Payload p = payload(StateType.SERVICE_AREA_CAPTURE);
        p.put("big_id", String.valueOf(bigId));
        p.put("datauuid", dataUuid);
        p.put("plateno", vehicle.getPlateNumber());
        p.put("servicename", service.getName());
        p.put("lon", service.getLon());
        p.put("lat", service.getLat());
        p.put("ipaddress", service.getIp());
        p.put("deviceip", service.getIp());
        p.put("servicecode", service.getCode());
        p.put("deviceid", service.getSeq());
        p.put("crosstime", FastTime.dbTime(point.getTime()));
        p.put("direction", plan.getDirection());
        p.put("directionname", plan.getDirection() == 0 ? "上行" : "下行");
        // vehicle_type / plate_type 在 opt2 是数值码列：旧实现写中文名（"小型汽车"）导致 i16 解析失败
        p.put("vehicletype", vehicle.getVehicleTypeCode());
        p.put("platetype", vehicle.getPlateTypeCode());
        p.put("vehiclebrand", 1 + (vehicle.getPlateCore().hashCode() & 0x7FFFFFFF) % 9);
        p.put("devicename", service.getName() + "卡口");
        p.put("axlecount", vehicle.getAxleCount());
        p.put("axles", String.valueOf(vehicle.getAxleCount()));
        p.put("rollvehicletype", 1);
        p.put("rollvehiclestype", "1");
        p.put("dangermark", "0");
        p.put("targetpicurl", picture("ServiceArea", service.getIp(), point.getTime()));
        p.put("platepicurl", picture("ServiceAreaPlate", service.getIp(), point.getTime()));
        p.put("load_time", loadTime(now));
        p.put("grade_level", "1");

        // 服务区的注册表主键是 datauuid（不是 big_id）：传错会导致 sourceKey 与契约推导值
        // 不一致，归档作业判 E006 拒收——实测占全部拒收的 100%。
        SimEvent event = base(StateType.SERVICE_AREA_CAPTURE, dataUuid, p, point.getTime(), now);
        event.setPointUuid(dataUuid);
        event.setPlateRaw(vehicle.getPlateNumber());
        event.setPlateKey(vehicle.getPlateCore());
        event.setLocationCode(serviceLocationCode(service));
        events.add(event);
    }

    /** 门架抓拍优先用真实 gantryip:IP；缺 IP 时退化为 gantry:门架编码（API 门架字典同样可解析）。 */
    private static String gantryLocationCode(RoadNetwork.Gantry gantry) {
        String ip = gantry.getIp();
        return ip != null && !ip.trim().isEmpty()
                ? "gantryip:" + ip.trim() : "gantry:" + gantry.getCode();
    }

    /** 收费站抓拍用真实 stationip:IP；缺 IP 时退化为 station:站编码。 */
    private static String stationLocationCode(RoadNetwork.TollStation toll) {
        String ip = toll.getIp();
        return ip != null && !ip.trim().isEmpty()
                ? "stationip:" + ip.trim() : "station:" + toll.getCode();
    }

    /** 服务区抓拍用真实 serviceip:IP；缺 IP 时退化为 service:服务区编码。 */
    private static String serviceLocationCode(RoadNetwork.ServiceArea service) {
        String ip = service.getIp();
        return ip != null && !ip.trim().isEmpty()
                ? "serviceip:" + ip.trim() : "service:" + service.getCode();
    }

    private SimEvent base(StateType type, String sourceKey, Payload payload, Instant time, Instant now) {
        SimEvent event = obtainEvent();
        event.setStateType(type);
        event.setSourceKey(sourceKey);
        event.setCaptureTime(time);
        event.setIngestTime(now);
        event.setPayload(payload);
        if (streaming) {
            // 立即消费：payload 是「每表一份」的复用实例，一旦离开本次调用就会被下一次 reset 覆盖，
            // 因此绝不允许先攒进列表再统一写（那样会把同一趟的 20 条门架流水写成同一条，主键冲突）。
            try {
                currentSink.accept(type, payload);
            } catch (Exception e) {
                throw new IllegalStateException("流式消费失败: " + type, e);
            }
            event.setPayload(null);
            eventPool.addLast(event);
        }
        return event;
    }

    /**
     * 生成单个服务区抓拍事件。稀疏表（服务区/称重/省界）在按行程生成时产量过低，
     * 批量造数需要能按表独立补数；这里复用同一套 payload 逻辑，保证行级字段仍然真实。
     */
    public SimEvent singleEvent(TripPlan plan, TripPoint point, Random random, Instant now) {
        StateType type;
        switch (point.getKind()) {
            case SERVICE:
                type = StateType.SERVICE_AREA_CAPTURE;
                break;
            case BORDER:
                type = StateType.BORDER_WEIGHING;
                break;
            case GANTRY:
                type = StateType.PROV_CAPTURE;
                break;
            case TOLL_ENTRY:
            case TOLL_EXIT:
                type = StateType.STATION_CAPTURE;
                break;
            default:
                type = null;
                break;
        }
        return singleEvent(type, plan, point, random, now);
    }

    /**
     * 按目标表（而非轨迹点类型）生成一条稀疏表流水。
     *
     * <p>旧实现只按 {@code point.getKind()} 分派：省界称重稀疏补数拿到的是普通门架点
     * （kind=GANTRY），于是落到 {@code addProvCapture}，把省界抓拍报文写进了称重表，
     * 称重表除 datauuid/plate/site_id 外全部为 NULL。</p>
     */
    public SimEvent singleEvent(StateType type, TripPlan plan, TripPoint point, Random random, Instant now) {
        if (type == null) {
            return null;
        }
        List<SimEvent> events = new ArrayList<SimEvent>();
        switch (type) {
            case SERVICE_AREA_CAPTURE:
                addServiceArea(events, plan, point, random, now);
                break;
            case BORDER_WEIGHING:
                addBorderWeighing(events, plan, point, random, now);
                break;
            case PROV_CAPTURE:
                addProvCapture(events, plan, point, random, now);
                break;
            case STATION_CAPTURE:
                addStationCapture(events, plan, point, random, now,
                        point.getKind() == TripPoint.Kind.TOLL_ENTRY);
                break;
            default:
                break;
        }
        return events.isEmpty() ? null : events.get(0);
    }

    private long nextId() {
        return ID_GENERATOR.nextId();
    }

    /** 同一批造数内 now 恒定，loadtime 只格式化一次。 */
    private String loadTime(Instant now) {
        long second = now.getEpochSecond();
        if (second != loadTimeSecond) {
            loadTimeSecond = second;
            loadTimeText = FastTime.dbTime(second);
        }
        return loadTimeText;
    }

    /** 使用当前时钟生成 UUIDv7（8-4-4-4-12 小写十六进制串）。 */
    /** package-private 仅为单测验证 UUID 形态与唯一性。 */
    String fastUuid() {
        return com.ruoyi.flink.common.util.UuidV7.nextString();
    }

    /** 以事件毫秒时间生成 UUIDv7，使 UUID 顺序与业务/分区时间对齐。 */
    String fastUuid(long epochMillis) {
        return com.ruoyi.flink.common.util.UuidV7.stringForTimestamp(epochMillis);
    }

    /**
     * 抓拍图片路径。
     *
     * <p>旧实现用 {@code replaceAll}（正则）拼日期段，每行两次格式化 + 两次正则替换，
     * 门架表 2 亿行等于 4 亿次正则编译执行；这里改成定长字符拷贝，输出逐字节一致。</p>
     */
    private String picture(String type, String ip, Instant time) {
        char[] stamp = new char[FastTime.DB_TIME_LENGTH];
        FastTime.dbTimeChars(time.getEpochSecond(), stamp);
        StringBuilder sb = new StringBuilder(160);
        sb.append("http://jxjt.isilon.com/lwcllssjcj/trailPhotos/").append(type).append('/')
                .append(stamp, 0, 4).append(stamp, 5, 2).append(stamp, 8, 2).append('/')
                .append(ip).append('_')
                .append(stamp, 0, 4).append(stamp, 5, 2).append(stamp, 8, 2)
                .append(stamp, 11, 2).append(stamp, 14, 2).append(stamp, 17, 2)
                .append(".jpg");
        return sb.toString();
    }

    private String weighingImages(String ip, Instant time) {
        StringBuilder sb = new StringBuilder("[");
        for (int i = 1; i <= 3; i++) {
            if (i > 1) {
                sb.append(',');
            }
            sb.append("{\"snapPicturePath\":\"").append(picture("borderwelghing", ip, time))
                    .append("\",\"snapPictureIndex\":").append(i).append('}');
        }
        return sb.append(']').toString();
    }

    private String axleArray(VehicleProfile vehicle, int speed) {
        StringBuilder sb = new StringBuilder("[");
        for (int i = 1; i <= vehicle.getAxleCount(); i++) {
            if (i > 1) {
                sb.append(',');
            }
            sb.append("{\"axleNo\":").append(i)
                    .append(",\"axleInfo\":").append(vehicle.getWeightKg() / vehicle.getAxleCount())
                    .append(",\"axleDistance\":").append(i == 1 ? "0.0" : "12.0")
                    .append(",\"axleSpeed\":").append(speed).append('}');
        }
        return sb.append(']').toString();
    }

    private String axleType(int axleCount) {
        switch (axleCount) {
            case 2:
                return "1+22";
            case 3:
                return "1+2+22";
            case 4:
                return "1+22+222";
            case 5:
                return "1+2+2+222";
            default:
                return "1+2+2+2+222";
        }
    }
}
