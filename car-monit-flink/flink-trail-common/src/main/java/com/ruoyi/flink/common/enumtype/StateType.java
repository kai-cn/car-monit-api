/*
 * @description 流水来源类型注册表。把「Kafka 消息里的 stateType」「存储轨迹点时使用的 stateType 前缀」
 *              「落库 ODS 表名」「业务主键字段」「该来源在轨迹语义中的角色」收敛到一处，
 *              避免在算子中散落 if/else，也避免新增来源时漏改某个分支。
 *              与《车辆轨迹数据说明文档2》第 4 节 Type 对应流水表严格对齐。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.enumtype;

import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/**
 * 流水来源类型。
 *
 * <p>命名说明：枚举名用于代码分支，{@code code} 用于 Kafka/JSON 契约，{@code pointPrefix}
 * 用于写入 {@code zdata_trail_fitting.trailpoints} 的 stateType 字段——历史上该字段带
 * {@code ZdTrails:} 前缀（见真实样本 {@code "stateType":"ZdTrails:FeeRecord"}），
 * 下游解析与大屏着色依赖该前缀，因此必须保持兼容。</p>
 */
public enum StateType {

    /** 省界称重：车辆经过省界称重门架时的称重抓拍。 */
    BORDER_WEIGHING("BorderWeighingCapture", "ZdTrails:BorderWeighing",
            "ods_szdn_province_border_vehicle_weight_newstructure",
            "datauuid", "checkTime", "plateNo", true, false, false),

    /** 门架抓拍：路段门架的高清卡口抓拍，是轨迹主干点。 */
    GANTRY_CAPTURE("GantryCapture", "ZdTrails:GantryCapture",
            "ods_rt_szdn_snapshot_flow_addcode",
            "datauuid", "snapshottime", "platenumber", true, false, false),

    /** 省界抓拍：省界断面抓拍，含车头/车身/车尾多组采集时间。 */
    PROV_CAPTURE("ProvCapture", "ZdTrails:ProvCapture",
            "ods_rt_szdn_snapshot_flow_provcapture_addcode",
            "guid", "headcapturetime", "platenumber", true, false, false),

    /**
     * 服务区抓拍。设计文档 v2 声称「未提供来源表」，但现网 DDL 中已存在
     * {@code ods_cxzt_fwqclls}（服务区车辆流水），因此这里补齐接入，
     * 不再把它当作不可用来源。
     */
    SERVICE_AREA_CAPTURE("ServiceAreaCapture", "ZdTrails:ServiceAreaCapture",
            "ods_cxzt_fwqclls",
            "datauuid", "crosstime", "plateno", true, false, false),

    /** 收费站抓拍：收费站车道抓拍，direction 表示入/出口。 */
    STATION_CAPTURE("StationCapture", "ZdTrails:StationCapture",
            "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
            "datauuid", "snapshottime", "platenumber", true, false, false),

    /**
     * 卡口流水（门架计费交易）。除抓拍外还携带入口信息（entime/entollstationhex），
     * 可作为「入口证据」的补充，但本身不代表行程结束。
     */
    FEE_RECORD("FeeRecord", "ZdTrails:FeeRecord",
            "ods_lwzxsfsj_fee_records_01",
            "big_id", "transtime", "vehicleplate", true, true, false),

    /** 收费站入口流水：行程起点证据。 */
    FEE_STATION_ENTER("FeeStationEnter", "ZdTrails:FeeStationEnter",
            "ods_lwzxsfsj_fee_station_enter_01",
            "id", "entime", "identifyvehicleid", false, true, false),

    /** 收费站出口流水：行程终点证据。 */
    FEE_STATION_EXIT("FeeStationExit", "ZdTrails:FeeStationExit",
            "ods_lwzxsfsj_fee_station_exit_01",
            "id", "extime", "envehicleid", false, false, true);

    private static final Map<String, StateType> BY_CODE;

    /**
     * 按「存储态前缀」索引（{@code ZdTrails:} 之后的部分）。
     *
     * <p>必须单独建索引：{@code code} 与 {@code pointPrefix} 并非总是同构——例如
     * {@code BORDER_WEIGHING} 的 code 是 {@code BorderWeighingCapture}，而存储态是
     * {@code ZdTrails:BorderWeighing}。若只用 code 反查，写入的轨迹点会解码失败。</p>
     */
    private static final Map<String, StateType> BY_POINT_PREFIX;

    static {
        Map<String, StateType> byCode = new HashMap<String, StateType>();
        Map<String, StateType> byPrefix = new HashMap<String, StateType>();
        for (StateType type : values()) {
            byCode.put(type.code.toLowerCase(), type);
            String prefix = type.pointPrefix;
            int idx = prefix.indexOf(':');
            byPrefix.put((idx >= 0 ? prefix.substring(idx + 1) : prefix).toLowerCase(), type);
        }
        // 历史兼容：SQL 解码函数早期输出 ZdTrails:ServiceArea，规范存储态为 ZdTrails:ServiceAreaCapture
        byPrefix.put("servicearea", SERVICE_AREA_CAPTURE);
        BY_CODE = Collections.unmodifiableMap(byCode);
        BY_POINT_PREFIX = Collections.unmodifiableMap(byPrefix);
    }

    private final String code;
    private final String pointPrefix;
    private final String table;
    private final String primaryKeyField;
    private final String eventTimeField;
    private final String plateField;
    private final boolean capturePoint;
    private final boolean entryEvidence;
    private final boolean exitEvidence;

    StateType(String code, String pointPrefix, String table, String primaryKeyField,
              String eventTimeField, String plateField,
              boolean capturePoint, boolean entryEvidence, boolean exitEvidence) {
        this.code = code;
        this.pointPrefix = pointPrefix;
        this.table = table;
        this.primaryKeyField = primaryKeyField;
        this.eventTimeField = eventTimeField;
        this.plateField = plateField;
        this.capturePoint = capturePoint;
        this.entryEvidence = entryEvidence;
        this.exitEvidence = exitEvidence;
    }

    public String code() {
        return code;
    }

    public String pointPrefix() {
        return pointPrefix;
    }

    public String table() {
        return table;
    }

    public String primaryKeyField() {
        return primaryKeyField;
    }

    public String eventTimeField() {
        return eventTimeField;
    }

    public String plateField() {
        return plateField;
    }

    /** 该来源是否会产生一个可绘制/可排序的轨迹点。 */
    public boolean isCapturePoint() {
        return capturePoint;
    }

    /** 该来源能否作为「行程已进入高速」的证据。 */
    public boolean isEntryEvidence() {
        return entryEvidence;
    }

    /**
     * 是否为「独立的行程起点信号」：只代表车辆新进入高速，而非行程中途的抓拍/计费点。
     *
     * <p>判定口径：{@code entryEvidence && !capturePoint}。目前只有收费站入口流水
     * （{@link #FEE_STATION_ENTER}）满足——它不产生轨迹点，纯粹标记起点。
     * 与之相对，{@link #FEE_RECORD}（卡口计费交易）虽然也携带入口信息、被标为
     * {@code entryEvidence=true}，但它本身是行程中途的抓拍点；若用它判定「又来了一趟」，
     * 一条正常行程内的多次计费流水会把轨迹误切成多个 cid，地图上表现为断裂/瞬移。
     * 聚合器的二次入场切分必须用本方法而不是 {@link #isEntryEvidence()}。</p>
     */
    public boolean isStandaloneEntrySignal() {
        return entryEvidence && !capturePoint;
    }

    /** 该来源能否作为「行程已驶出高速」的证据。 */
    public boolean isExitEvidence() {
        return exitEvidence;
    }

    /**
     * 解析来源编码，兼容 {@code ZdTrails:GantryCapture}、{@code gantryCapture} 等写法。
     *
     * <p>解析顺序：先按业务 code 匹配，再按存储态前缀匹配。后者保证
     * {@code encode → decode} 对 8 类来源全部可逆，不会出现「能写进去、读不出来」。</p>
     *
     * @param raw 原始编码，可为空
     * @return 匹配的枚举；无法识别时返回 {@code null}（调用方必须写入 DLQ，不能静默丢弃）
     */
    public static StateType fromCode(String raw) {
        if (raw == null) {
            return null;
        }
        String normalized = raw.trim();
        int idx = normalized.indexOf(':');
        if (idx >= 0) {
            normalized = normalized.substring(idx + 1);
        }
        normalized = normalized.toLowerCase();
        StateType matched = BY_CODE.get(normalized);
        return matched != null ? matched : BY_POINT_PREFIX.get(normalized);
    }

    /** 返回带 {@code ZdTrails:} 前缀的存储态 stateType。 */
    public String storedStateType() {
        return pointPrefix;
    }
}
