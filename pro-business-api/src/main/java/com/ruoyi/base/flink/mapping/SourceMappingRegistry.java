package com.ruoyi.base.flink.mapping;

import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.util.TrailJsonCodec;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 来源映射注册表。
 *
 * <p>8 类来源的字段映射在此冻结；新增来源只改这里和配置，不改聚合算子。
 * 服务区抓拍（ServiceAreaCapture）尚未拿到正式表/字段契约，默认禁用。</p>
 */
public class SourceMappingRegistry implements Serializable {

    private static final long serialVersionUID = 1L;

    private final Map<String, SourceFieldMapping> byStateType = new LinkedHashMap<>();
    private final List<SourceFieldMapping> mappings = new ArrayList<>();

    public static SourceMappingRegistry defaults(boolean serviceAreaEnabled) {
        SourceMappingRegistry registry = new SourceMappingRegistry();

        registry.add(SourceFieldMapping.of(
                "GantryCapture", 10,
                new String[]{"ods_rt_szdn_snapshot_flow_addcode"},
                new String[]{"snapshottime", "snapshottimeunix"},
                new String[]{"platenumber"},
                new String[]{"datauuid", "big_id"},
                new String[]{"deviceip"},
                "gantryip:",
                null,
                new String[]{"gantrycode", "gantryname", "roadcode", "roadname", "sectioncode",
                        "sectionname", "tollcode", "tollname", "orgcode", "orgname", "pileno",
                        "laneid", "direction", "platecolor", "platecolorcode", "cartypecode"}
        ));

        registry.add(SourceFieldMapping.of(
                "BorderWeighingCapture", 20,
                new String[]{"ods_szdn_province_border_vehicle_weight_newstructure"},
                new String[]{"checkTime", "checkTimeUnix"},
                new String[]{"plateNo"},
                new String[]{"datauuid"},
                new String[]{"location"},
                "",
                null,
                new String[]{"siteId", "driveNo", "plateColor", "plateColorCode", "plateTypeCode",
                        "vehicleType", "vehicleTypeCode", "vehicleSpeed", "isOverweight",
                        "axleNum", "overWeight", "vehicleWeight", "limitWeight"}
        ));

        registry.add(SourceFieldMapping.of(
                "ProvCapture", 30,
                new String[]{"ods_rt_szdn_snapshot_flow_provcapture_addcode"},
                new String[]{"headcapturetime", "sidecapturetime", "tailcapturetime",
                        "headcapturetimeunix", "sidecapturetimeunix", "tailcapturetimeunix"},
                new String[]{"platenumber", "tailplatenumber"},
                new String[]{"guid", "datauuid", "big_id"},
                new String[]{"deviceip"},
                "gantryip:",
                null,
                new String[]{"gantryid", "axlecount", "speed", "carclass", "carlength",
                        "carmodels", "cartype", "platecolorcode", "wheelbase", "headdrivingdirection",
                        "sidedrivingdirection"}
        ));

        if (serviceAreaEnabled) {
            registry.add(SourceFieldMapping.of(
                    "ServiceAreaCapture", 40,
                    new String[]{"ods_cxzt_fwqclls"},
                    new String[]{"snapshottime", "capturetime", "captureTime"},
                    new String[]{"platenumber", "plateNumber"},
                    new String[]{"datauuid", "big_id", "id"},
                    new String[]{"deviceip", "deviceId"},
                    "serviceip:",
                    null,
                    new String[]{"areaid", "areaname", "deviceid", "laneid", "parkingtime"}
            ));
        } else {
            registry.add(SourceFieldMapping.disabled("ServiceAreaCapture", 40));
        }

        registry.add(SourceFieldMapping.of(
                "StationCapture", 50,
                new String[]{"ods_rt_szdn_snapshot_flow_stationcapture_addcode"},
                new String[]{"snapshottime", "snapshottimeunix"},
                new String[]{"platenumber"},
                new String[]{"datauuid", "big_id"},
                new String[]{"deviceip"},
                "stationip:",
                null,
                new String[]{"deviceid", "tollcode", "tollname", "orgcode", "laneid",
                        "cardirectioncode", "maindirection", "maindirectionname", "cartypecode",
                        "platecolorcode", "snappicturepath"}
        ));

        registry.add(SourceFieldMapping.of(
                "FeeRecord", 60,
                new String[]{"ods_lwzxsfsj_fee_records_01"},
                new String[]{"transtime"},
                new String[]{"vehicleplate"},
                new String[]{"big_id", "tradeid", "passid"},
                new String[]{"gantryid", "gantryhex"},
                "gantry:",
                null,
                new String[]{"gantryid", "gantryhex", "fee", "feegroup", "gantrytype",
                        "axlecount", "vehicleclass", "feemileage", "transtype", "mediatype",
                        "paytype", "feevehicletype", "gantryordernum", "lastgantryhex"}
        ));

        registry.add(SourceFieldMapping.of(
                "FeeStationEnter", 70,
                new String[]{"ods_lwzxsfsj_fee_station_enter_01"},
                new String[]{"entime"},
                new String[]{"vehicleid", "identifyvehicleid"},
                new String[]{"bigId", "big_id", "passid", "cid"},
                new String[]{"entollstationid", "entolllaneid"},
                "station:",
                Boolean.TRUE,
                new String[]{"entollstationid", "entollstationname", "entolllaneid", "enaxlecount",
                        "enweight", "vehicleclass", "vehicletype", "mediatype", "lanetype", "passid",
                        "identifyvehicleid", "vehicleid"}
        ));

        registry.add(SourceFieldMapping.of(
                "FeeStationExit", 80,
                new String[]{"ods_lwzxsfsj_fee_station_exit_01"},
                new String[]{"extime"},
                new String[]{"envehicleid", "exvehicleid", "identifyvehicleid"},
                new String[]{"bigId", "big_id", "passid"},
                new String[]{"extollstationid", "extolllaneid"},
                "station:",
                Boolean.FALSE,
                new String[]{"extollstationid", "extollstationname", "extolllaneid",
                        "enaxlecount", "enweight", "exweight", "exvehicleclass", "exvehicletype",
                        "fee", "payfee", "feemileage", "mediatype", "paytype", "passid",
                        "identifyvehicleid", "axlecount", "entime", "extime"}
        ));

        return registry;
    }

    public void add(SourceFieldMapping mapping) {
        mappings.add(mapping);
        byStateType.put(mapping.key(), mapping);
    }

    public SourceFieldMapping byStateType(String stateType) {
        if (stateType == null) {
            return null;
        }
        return byStateType.get(TrailJsonCodec.stripPrefix(stateType).trim().toUpperCase(Locale.ROOT));
    }

    public SourceFieldMapping byTable(String table) {
        for (SourceFieldMapping mapping : mappings) {
            if (mapping.isEnabled() && mapping.matchesTable(table)) {
                return mapping;
            }
        }
        return null;
    }

    /**
     * 解析顺序：显式 stateType -> 来源表 -> 按关键字段推断。
     * 这样旧 Topic 未带 stateType 时仍可兼容，但推断失败必须写 DLQ。
     */
    public SourceFieldMapping resolve(String stateType, String table, JSONObject data) {
        SourceFieldMapping mapping = byStateType(stateType);
        if (mapping != null && mapping.isEnabled()) {
            return mapping;
        }
        mapping = byTable(table);
        if (mapping != null) {
            return mapping;
        }
        return infer(data);
    }

    private SourceFieldMapping infer(JSONObject data) {
        if (data == null) {
            return null;
        }
        if (data.containsKey("vehicleplate")
                && (data.containsKey("transtime") || data.containsKey("gantryid")
                || data.containsKey("big_id") || data.containsKey("bigId"))) {
            return byStateType("FeeRecord");
        }
        // extime 是出口的最强特征：出口行即使带 entollstationid（入口字段）也不能判成入口
        if (data.containsKey("extime")) {
            return byStateType("FeeStationExit");
        }
        if (data.containsKey("exvehicleid") || data.containsKey("extollstationid")) {
            return byStateType("FeeStationExit");
        }
        if (data.containsKey("entime") || data.containsKey("vehicleid")
                || data.containsKey("entollstationid")) {
            return byStateType("FeeStationEnter");
        }
        if (data.containsKey("tailcapturetime") || data.containsKey("headcapturetime")) {
            return byStateType("ProvCapture");
        }
        if (data.containsKey("checkTime") && data.containsKey("plateNo")) {
            return byStateType("BorderWeighingCapture");
        }
        // 门架/收费站抓拍：即使缺少车牌或时间，也要能识别来源，才能给出准确的
        // MISSING_PLATE / INVALID_CAPTURE_TIME 错误码，而不是笼统的 UNKNOWN_SOURCE。
        boolean snapshotFields = data.containsKey("snapshottime")
                || data.containsKey("deviceip")
                || data.containsKey("gantrycode")
                || data.containsKey("gantryname")
                || data.containsKey("tollcode")
                || data.containsKey("tollname")
                || data.containsKey("datauuid")
                || (data.containsKey("big_id") && data.containsKey("platenumber"));
        if (snapshotFields) {
            boolean station = (data.containsKey("tollcode") || data.containsKey("tollname"))
                    && !data.containsKey("gantrycode") && !data.containsKey("gantryname");
            return byStateType(station ? "StationCapture" : "GantryCapture");
        }
        return null;
    }

    public List<SourceFieldMapping> all() {
        return new ArrayList<>(mappings);
    }

    /** 启动自检：启用的来源必须有时间/车牌/主键字段。 */
    public void validateEnabledMappings() {
        for (SourceFieldMapping mapping : mappings) {
            if (!mapping.isEnabled()) {
                continue;
            }
            if (mapping.getTimeFields().isEmpty() || mapping.getPlateFields().isEmpty()
                    || mapping.getIdFields().isEmpty()) {
                throw new IllegalStateException("来源映射不完整: " + mapping.getStateType());
            }
        }
    }
}
