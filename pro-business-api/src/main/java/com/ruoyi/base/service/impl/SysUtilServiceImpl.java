package com.ruoyi.base.service.impl;


import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.domain.*;
import com.ruoyi.base.forest.SysBaseClient;
import com.ruoyi.base.service.*;
import com.ruoyi.common.constant.Constants;
import com.ruoyi.common.constant.HttpStatus;
import com.ruoyi.common.core.domain.AjaxResult;
import com.ruoyi.common.core.redis.RedisCache;
import com.ruoyi.common.core.redis.RedisConfig;
import com.ruoyi.common.core.redis.RedisSourceFactory;
import com.ruoyi.common.utils.CommonUtil;
import com.ruoyi.common.utils.SuspiciousSyncSignatureUtils;
import com.ruoyi.common.utils.StringUtils;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import com.ruoyi.common.core.redis.LettuceClusterClient;

import jakarta.annotation.Resource;
import org.springframework.data.redis.core.StringRedisTemplate;

import java.math.BigDecimal;
import java.text.SimpleDateFormat;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.*;
import java.util.stream.Collectors;

/**
 * 服务区基础信息Service业务层处理
 *
 * @author ruoyi
 * @date 2025-08-29
 */
@Slf4j
@Service
public class SysUtilServiceImpl implements ISysUtilService {


    public static final String BORDER_WEIGHING_CAPTURE = "BorderWeighingCapture";
    public static final String GANTRY_CAPTURE = "GantryCapture";
    public static final String PROV_CAPTURE = "ProvCapture";
    public static final String SERVICE_AREA_CAPTURE = "ServiceAreaCapture";
    public static final String STATION_CAPTURE = "StationCapture";

    public static final String FeeRecord = "FeeRecord";
    public static final String FeeStationEnter = "FeeStationEnter";
    public static final String FeeStationExit = "FeeStationExit";

    public static final String redisBiteKey = "sys_config:syncSuspiciousCar_bite"; // 比例默认为0.5
    public static final String redisTimeKey = "sys_config:syncSuspiciousCar_time"; // 默认2天
    public static final String supoer_mjnum = "sys_config:supoer_mjnum"; //  跨省：门架数量 5个
    public static final String road_supoer_mjnum = "sys_config:road_supoer_mjnum"; // 路段： 门架数量 3个

    public static final String jholiday_time = "sys_config:jholiday_time"; // 节假日时间


    @Value("${suspicious-sync.secret:}")
    private String suspiciousSyncSecret;

    @Autowired
    private RedisCache redisCache;

    @Autowired
    private StringRedisTemplate stringRedisTemplate;

    /** Flink 实时轨迹 Redis 键前缀：trail:live:<plate>:<cid> / trail:live:plate:<plate>:active */
    private static final String LIVE_TRAIL_KEY_PREFIX = "trail:live:";
    private static final String LIVE_TRAIL_ACTIVE_PREFIX = "trail:live:plate:";
    private static final DateTimeFormatter TRAIL_TIME_FMT = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    @Autowired
    private RedisSourceFactory redisSourceFactory;

    @Resource
    private RedisConfig redisConfig;

    @Autowired
    private IZdataTrailTracksService zdataTrailTracksService;

    @Autowired
    private IOdsSzdnProvinceBorderVehicleWeightNewstructureService provinceBorderVehicleWeightNewstructureService;

    @Autowired
    private IOdsRtSzdnSnapshotFlowAddcodeService snapshotFlowAddcodeService;

    @Autowired
    private IOdsRtSzdnSnapshotFlowProvcaptureAddcodeService provcaptureAddcodeService;

    @Autowired
    private IOdsRtSzdnSnapshotFlowStationcaptureAddcodeService stationcaptureAddcodeService;


    @Autowired
    private IOdsSzdnTollStationIpService odsSzdnTollStationIpService;


    @Autowired
    private IOdsSzdnGantryIpService odsSzdnGantryIpService;

    @Autowired
    private IOdsLwzxsfsjFeeRecords01Service feeRecords01Service;
    @Autowired
    private IOdsLwzxsfsjFeeStationEnter01Service feeStationEnter01Service;
    @Autowired
    private IOdsLwzxsfsjFeeStationExit01Service feeStationExit01Service;

    @Autowired
    private IZdataLocationDictService zdataLocationDictService;
    @Autowired
    private IOdsCxztFwqcllsService fwqcllsService;
    @Autowired
    private IDwdLcztFwqjcxxService fwqjcxxService;
    @Autowired
    private IOdsSzdnSectionService sectionService;


    @Value("${isLocalhost}")
    private String isLocalhost;

    @Autowired
    private IOdsSzdnGantryService odsSzdnGantryService;

    @Autowired
    private IOdsSzdnTollService odsSzdnTollService;

    @Resource
    private SysBaseClient sysBaseClient;


    /**
     * 设置cache key
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String getCacheKey(String configKey) {
        return Constants.trail + configKey;
    }


    /**
     * 可疑车辆
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String getSuspiciousKey(String curData, String configKey) {
        return Constants.car_uspicious + curData + ":" + configKey;
    }

    /**
     * 门架抓拍流水
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String snapshotFlowListKey(String curData, String configKey) {
        return Constants.snapshotFlowList + curData + ":" + configKey;
    }

    /**
     *  门架流水key
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String feeRecordsListKey(String curData, String configKey) {
        return Constants.feeRecordsList + curData + ":" + configKey;
    }

    /**
     * 轨迹点key：有轨迹
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String trailFittingKey(String curData, String configKey) {
        return Constants.trailFittingList + curData + ":" + configKey;
    }


    /**
     * 轨迹点key：无轨迹
     *
     * @param configKey 参数键
     * @return 缓存键key
     */
    private String trailUnFittingKey(String curData, String configKey) {
        return Constants.trailUnFittingList + curData + ":" + configKey;
    }


    /**
     * 新增或者修改车辆信息
     *
     * @param sysUtil 基础类
     * @return 结果
     */
    public AjaxResult saveRedis(SysUtil sysUtil) {

        log.info("获取的配置信息："+redisConfig.getClusterNodes()+"--本地配置："+isLocalhost);



        // ----------测试LettuceClusterClient
       /* LettuceClusterClient jedisCluster  = redisSourceFactory.createSource(redisConfig);
        List<String> carList = new ArrayList<String>();
        carList.add("苏CMA262");
        carList.add("苏F5HK60");
        carList.add("苏FD0A86");
        carList.add("苏MF3652");
        carList.add("赣A0253J");
        for (String carNo : carList) {
            String key = this.getCacheKey(carNo);
            String keyValue = jedisCluster.get(key);
            log.info("生产redis：" + key + "对应的轨迹点：" + keyValue);
            redisCache.setCacheObject(key, keyValue);
        }*/

        // ----------zdata_trail_tracks作废
       /* ZdataTrailTracks zdataTrailTracks = new ZdataTrailTracks();
        zdataTrailTracks.setPlateKey("赣CEA826");
        List<ZdataTrailTracks> trackList1 = zdataTrailTracksService.selectZdataTrailTracksList(zdataTrailTracks);
        for (ZdataTrailTracks trackBo : trackList1) {
            List<TrailBo> josnList = JSON.parseArray(trackBo.getTrailPoints(), TrailBo.class);
            // redisCache.setCacheObject(this.getCacheKey(trackBo.getPlateKey()), trackBo.getTrailPoints());
        }*/

/*
        CarParaVO carParaVO = new CarParaVO();
        carParaVO.setCarNo("赣FC0278");
        List<ZdataTrailTracks> trackList = zdataTrailTracksService.getHistoryTrail(carParaVO);
        for (ZdataTrailTracks trackBo : trackList) {
            try {
                List<TrailBo> trailBoList = this.getTrailBoList(trackBo.getTrailPoints());
                String test = "111";

                // redisCache.setCacheObject(this.getCacheKey(trackBo.getPlateKey()),JSON.toJSONString(trailBoList));
            } catch (Exception e) {
                e.printStackTrace();
                log.error("解析错误！");
            }
        }*/


       /* Collection<String> keys = redisCache.keys(residDist + "*");
        if (null != keys && keys.size() > 0){
            for (String key : keys) {
                String keyValue = redisCache.getCacheObject(key);
                List<TrailBo> josnList = new ArrayList<TrailBo>();
                if (CommonUtil.isNotBlank(keyValue)) {
                    josnList = JSON.parseArray(keyValue, TrailBo.class);
                }
                log.info("本地redis：" + key + "对应的轨迹点：" + keyValue);
            }
        }*/

       /* String carNo = "闽B105AK";
        String key = this.getCacheKey(carNo);
        String keyValue = redisCache.getCacheObject(key);
        List<TrailBo> josnList = new ArrayList<TrailBo>();
        if (CommonUtil.isNotBlank(keyValue)) {
            josnList = JSON.parseArray(keyValue, TrailBo.class);

            TrailBo trailBo = new TrailBo();
            trailBo.setPointUuid(StringUtils.getUUID());
            trailBo.setStateType("ServiceAreaCapture");
            trailBo.setCaptureTime("2025-10-14 13:46:42");
            trailBo.setLocationCode("serviceip:172.16.204.101");
            trailBo.setLocationName("泰和北服务区");
            trailBo.setStandardCode("G1517360826W0030");
            trailBo.setLocationId("G1517360826W0030");
            trailBo.setPlatenumber(carNo);
            josnList.add(trailBo);

            redisCache.setCacheObject(key, JSON.toJSONString(josnList));
        }

        String keyValue1 = redisCache.getCacheObject(key);*/

        return AjaxResult.success();
    }



    /**
     * 同步轨迹
     *
     * @param carParaVO carParaVO 车俩列表
     * @return 结果
     */
    public void syncTrack(CarParaVO carParaVO) {
        List<String> carNoList = loadKeyVehiclePlates();
        if (carNoList.isEmpty()) {
            log.warn("[实时轨迹同步] car_list_jc/car_list 为空，跳过本次同步");
            return;
        }
        boolean local = "local".equals(CommonUtil.isNull(isLocalhost));
        log.info("获取的配置信息：{}--本地配置：{}--同步车辆数量：{}",
                redisConfig.getClusterNodes(), isLocalhost, carNoList.size());
        LettuceClusterClient jedisCluster = null;
        if (!local) {
            jedisCluster = redisSourceFactory.createSource(redisConfig);
        }

        SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
        long oneDayMillis = 24 * 60 * 60 * 1000L;
        int written = 0;
        for (String carNo : carNoList) {
            List<TrailBo> rawList = loadRealtimeTrailPoints(carNo, local, jedisCluster);
            List<TrailBo> josnList = new ArrayList<TrailBo>();
            for (TrailBo trailBo : rawList) {
                if (local) {
                    josnList.add(trailBo);
                    continue;
                }
                // 生产环境只保留 24 小时内的实时轨迹点
                if (CommonUtil.isNotBlank(trailBo.getCaptureTime())) {
                    try {
                        Date captureTimeDate1 = format2.parse(trailBo.getCaptureTime());
                        long diff = Math.abs(new Date().getTime() - captureTimeDate1.getTime());
                        if (diff <= oneDayMillis) {
                            josnList.add(trailBo);
                        }
                    } catch (Exception e) {
                        log.info("实时轨迹日期解析失败------------{}", e.toString());
                    }
                }
            }
            List<TrailBo> rtnList = this.mapTrailBoList(josnList);
            if (rtnList != null && rtnList.size() > 0) {
                SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
                String formattedDate = sdf.format(new Date());

                ZdataTrailTracks tracks = new ZdataTrailTracks();
                tracks.setPlateKey(carNo);
                tracks.setUuid(carNo + "@@" + formattedDate);
                tracks.setFlag("currentTrack"); // 实时轨迹

                TrailInfo trailInfo = this.changeData(tracks, rtnList); // 获取设备的经纬度
                trailInfo.setTrailUuid(carNo);
                redisCache.setCacheObject(Constants.car_curent_trail + carNo, trailInfo);
                written++;
            }
        }
        log.info("[实时轨迹同步] 重点车辆 {} 辆，写入 car_curent_trail {} 条", carNoList.size(), written);
    }

    /**
     * 读取重点车辆车牌列表：优先 car_list_jc（后端 updateRedisCarList 维护的 CarVO 列表），
     * 缺失时回退 car_list（CarInfo 列表），避免缓存版本不一致时静默同步 0 辆车。
     */
    private List<String> loadKeyVehiclePlates() {
        Set<String> plates = new LinkedHashSet<String>();
        collectPlatesFromJson(Constants.car_list_jc, plates);
        if (plates.isEmpty()) {
            collectPlatesFromJson(Constants.car_list, plates);
        }
        return new ArrayList<String>(plates);
    }

    private void collectPlatesFromJson(String key, Set<String> out) {
        try {
            String raw = stringRedisTemplate.opsForValue().get(key);
            if (CommonUtil.isBlank(raw)) {
                return;
            }
            JSONArray array = JSON.parseArray(raw);
            if (array == null) {
                return;
            }
            for (Object o : array) {
                if (o instanceof JSONObject) {
                    String carNo = CommonUtil.isNull(((JSONObject) o).getString("carNo")).trim();
                    if (!carNo.isEmpty()) {
                        out.add(carNo);
                    }
                }
            }
        } catch (Exception e) {
            log.warn("[实时轨迹同步] 解析车辆列表缓存失败 key={}: {}", key, e.toString());
        }
    }

    /**
     * 读取单车实时轨迹点：
     * 1) 兼容旧缓存键 trail:{carNo}（JSON 数组字符串，外层可能带引号）；
     * 2) Flink 实时轨迹键 trail:live:plate:{plate}:active -> trail:live:{plate}:{cid}（JSON 对象，points 为 JSON 字符串数组）。
     */
    private List<TrailBo> loadRealtimeTrailPoints(String carNo, boolean local, LettuceClusterClient cluster) {
        String legacyRaw = null;
        try {
            legacyRaw = local
                    ? stringRedisTemplate.opsForValue().get(Constants.trail + carNo)
                    : (cluster == null ? null : cluster.get(Constants.trail + carNo));
        } catch (Exception e) {
            log.warn("[实时轨迹同步] 读取旧轨迹键失败 plate={}: {}", carNo, e.toString());
        }
        List<TrailBo> list = parseLegacyTrailArray(legacyRaw);
        if (!list.isEmpty()) {
            return list;
        }
        try {
            String activeKey = LIVE_TRAIL_ACTIVE_PREFIX + carNo + ":active";
            String liveKey = local
                    ? stringRedisTemplate.opsForValue().get(activeKey)
                    : (cluster == null ? null : cluster.get(activeKey));
            if (CommonUtil.isBlank(liveKey)) {
                return list;
            }
            String liveRaw = local
                    ? stringRedisTemplate.opsForValue().get(liveKey)
                    : cluster.get(liveKey);
            if (CommonUtil.isBlank(liveRaw)) {
                return list;
            }
            JSONObject live = JSON.parseObject(liveRaw);
            if (live == null) {
                return list;
            }
            JSONArray points = live.getJSONArray("points");
            if (points != null) {
                for (Object p : points) {
                    JSONObject pointObj = null;
                    if (p instanceof JSONObject) {
                        pointObj = (JSONObject) p;
                    } else if (p instanceof String) {
                        pointObj = JSON.parseObject((String) p);
                    }
                    if (pointObj != null) {
                        list.add(toTrailBo(pointObj));
                    }
                }
            }
        } catch (Exception e) {
            log.warn("[实时轨迹同步] 读取 Flink 实时轨迹失败 plate={}: {}", carNo, e.toString());
        }
        return list;
    }

    private List<TrailBo> parseLegacyTrailArray(String raw) {
        List<TrailBo> list = new ArrayList<TrailBo>();
        if (CommonUtil.isBlank(raw)) {
            return list;
        }
        try {
            String text = raw.trim();
            if (text.startsWith("\"")) {
                Object unquoted = JSON.parse(text);
                if (unquoted instanceof String) {
                    text = ((String) unquoted).trim();
                }
            }
            if (!text.startsWith("[")) {
                return list;
            }
            JSONArray array = JSON.parseArray(text);
            if (array != null) {
                for (Object o : array) {
                    if (o instanceof JSONObject) {
                        list.add(toTrailBo((JSONObject) o));
                    }
                }
            }
        } catch (Exception e) {
            log.warn("[实时轨迹同步] 解析旧轨迹数组失败: {}", e.toString());
        }
        return list;
    }

    private TrailBo toTrailBo(JSONObject jsonObj) {
        TrailBo trailBo = new TrailBo();
        String stateType = CommonUtil.isNull(jsonObj.getString("stateType"));
        if (stateType.startsWith("ZdTrails:")) {
            stateType = stateType.substring("ZdTrails:".length());
        }
        trailBo.setStateType(stateType);
        trailBo.setPointUuid(jsonObj.getString("pointUuid"));
        trailBo.setCaptureTime(normalizeTrailCaptureTime(jsonObj.getString("captureTime")));
        trailBo.setLocationCode(jsonObj.getString("locationCode"));
        trailBo.setLocationName(jsonObj.getString("locationName"));
        trailBo.setStandardCode(jsonObj.getString("standardCode"));
        trailBo.setLocationId(jsonObj.getString("locationId"));
        trailBo.setPlatenumber(jsonObj.getString("platenumber"));
        trailBo.setSectionCode(jsonObj.getString("sectionCode"));
        trailBo.setOrgCode(jsonObj.getString("orgCode"));
        String pileno = jsonObj.getString("pileNo");
        if (CommonUtil.isBlank(pileno)) {
            pileno = jsonObj.getString("pileno");
        }
        trailBo.setPileno(pileno);
        String lon = jsonObj.getString("lon");
        if (CommonUtil.isBlank(lon)) {
            lon = jsonObj.getString("longitude");
        }
        String lat = jsonObj.getString("lat");
        if (CommonUtil.isBlank(lat)) {
            lat = jsonObj.getString("latitude");
        }
        if (CommonUtil.isNotBlank(lon)) {
            trailBo.setLon(new BigDecimal(lon));
        }
        if (CommonUtil.isNotBlank(lat)) {
            trailBo.setLat(new BigDecimal(lat));
        }
        Object direction = jsonObj.get("direction");
        if (direction != null) {
            trailBo.setDirection(String.valueOf(direction));
        }
        trailBo.setDevCode(trailBo.getStandardCode());
        trailBo.setDevName(trailBo.getLocationName());
        return trailBo;
    }

    private String normalizeTrailCaptureTime(String captureTime) {
        String t = CommonUtil.isNull(captureTime).trim();
        if (t.isEmpty()) {
            return t;
        }
        if (t.indexOf('T') > -1) {
            try {
                OffsetDateTime odt = OffsetDateTime.parse(t);
                return odt.atZoneSameInstant(ZoneId.systemDefault()).format(TRAIL_TIME_FMT);
            } catch (Exception e) {
                if (t.length() >= 19) {
                    return t.substring(0, 19).replace('T', ' ');
                }
            }
        }
        return t;
    }

    /**
     * Redis 配置项统一转字符串读取：兼容 FastJson2 把 "2" 反序列化为 String、把 0 反序列化为 Integer 的情况，
     * 避免历史代码直接强转 String 抛 ClassCastException。
     */
    private String getConfigString(String key) {
        Object value = redisCache.getCacheObject(key);
        return value == null ? "" : String.valueOf(value).trim();
    }


    /**
     * 数据转换
     *
     * @param josnList
     * @return 结果
     */
    public TrailInfo changeData(ZdataTrailTracks tracks, List<TrailBo> josnList) {

        TrailInfo trailInfo = new TrailInfo();


        if (null != josnList && josnList.size() >0) {
        }else{
            trailInfo.setTracks(tracks);
            List<TrailBo> tempList = new ArrayList<>();
            trailInfo.setTrailList(tempList);
            return trailInfo;
        }

        String serviceAreaCaptureUUids = ""; // 服务区抓拍

        for (TrailBo trailBo : josnList) {
            String pointUuid = trailBo.getPointUuid();
            String stateType = CommonUtil.isNull(trailBo.getStateType());
            if (stateType.equals(SERVICE_AREA_CAPTURE)){
                serviceAreaCaptureUUids += pointUuid + ",";
            }
        }

        // 服务区抓拍
        /*Map<String, OdsCxztFwqclls> fwqcllsMap = new HashMap<>();
        serviceAreaCaptureUUids = CommonUtil.deleteEnd(serviceAreaCaptureUUids);
        if (CommonUtil.isNotBlank(serviceAreaCaptureUUids)) {
            fwqcllsMap = fwqcllsService.selectOdsCxztFwqcllsByQueryUuids(serviceAreaCaptureUUids);
        }*/


        // 收费站ip
        Map<String, OdsSzdnTollStationIp> szdnTollMap = odsSzdnTollStationIpService.selectStationIpMap();

        // 收费站code
        Map<String,OdsSzdnToll> odsSzdnTollMap = odsSzdnTollService.getRedisMap();

        // 门架IP
        Map<String, OdsSzdnGantryIp> szdnGantryMap = odsSzdnGantryIpService.selectOdsSzdnGantryIpMap();

        // 门架主表缓存（按 gantryCode 索引）：部分门架无 IP 记录，不在 szdnGantryMap 中
        Map<String, OdsSzdnGantry> gantryCodeMap = new HashMap<String, OdsSzdnGantry>();
        List<OdsSzdnGantry> gantryRedisList = odsSzdnGantryService.getGantryRedis();
        if (gantryRedisList != null) {
            for (OdsSzdnGantry g : gantryRedisList) {
                if (g != null && CommonUtil.isNotBlank(g.getGantryCode())) {
                    gantryCodeMap.put(g.getGantryCode(), g);
                }
            }
        }

        // 位置信息
        Map<String,ZdataLocationDict> locationMap = zdataLocationDictService.getRedisList();

     /*   // 服务区信息
        Map<String, DwdLcztFwqjcxx> serviceNameMap = fwqjcxxService.getServiceNameMap();*/

        // 根据路段查询路线map
        Map<String, OdsSzdnSection> sectionMap = sectionService.getSectionMap();



        String firtStationCode = "";
        // 入栈口名称
        String firtStationName = "";
        // 入栈口时间
        String firtStationTime= "";

        /** 车牌颜色（字典：1白色2黑色） */
        String plateColor = "";

        /** 车型 */
        String carType = "";

        /** 车种 */
        String carVehicle= "";

        /** 轴数 */
        Long carNum = null;

        // 1-OBU 2-CPC卡 3-纸券 9-无通行介质,4- M1卡
        String passType= "";

        /**
         * 查询类型
         */
        String indexType ="";

        for (TrailBo trailBo : josnList) {
            // --------------抓拍信息
            String pointUuid = trailBo.getPointUuid();
            String locationCode = CommonUtil.isNull(trailBo.getLocationCode()); // 设备IP地址
            String stateType = CommonUtil.isNull(trailBo.getStateType());  // 流水来源类型标识:可作为维度字段，用于回溯数据来源、确定查找目标表

            String sectionCode = CommonUtil.isNull(trailBo.getSectionCode());
            String pileno = CommonUtil.isNull(trailBo.getPileno());
            BigDecimal lon = trailBo.getLon();
            BigDecimal lat = trailBo.getLat();
            String roadCode = "";

            // 这个要查询数据库拿---
            if (CommonUtil.isNotBlank(sectionCode)) {
                if (sectionMap.containsKey(sectionCode)){
                    OdsSzdnSection section = sectionMap.get(sectionCode);
                    roadCode = CommonUtil.isNull(section.getRoadCode());
                    trailBo.setRoadCode(roadCode);
                }
            }

            switch (stateType) {
                case BORDER_WEIGHING_CAPTURE:
                    // 省界称重
                    indexType ="gantryType"; // 门架
                    break;
                case GANTRY_CAPTURE:
                    // 门架抓拍
                    indexType ="gantryType"; // 门架
                    break;
                case PROV_CAPTURE:
                    // 省界抓拍
                    indexType ="gantryType"; // 门架
                    break;
                case SERVICE_AREA_CAPTURE:
                    // 服务区抓拍
                    indexType ="service_area"; // 服务区
                    break;
                case STATION_CAPTURE:
                    // 收费站抓拍
                    indexType ="stationType"; // 收费站
                    break;
                case FeeRecord:
                    // 卡口流水
                    indexType = "gantryType"; // 门架
                    break;
                case FeeStationEnter:
                    // 收费站入口流水
                    indexType = "stationType"; // 收费站
                    break;
                case FeeStationExit:
                    // 收费站出口流水
                    indexType ="stationType"; // 收费站
                    break;
            }

            //---------------通过位置信息查询设备
            String devLocatCode = "";
            if (locationMap.containsKey(locationCode)){
                devLocatCode = CommonUtil.isNull(locationMap.get(locationCode).getStandardCode()); // 收费站/门架code
            }

            String devCodeId = CommonUtil.isNull(trailBo.getDevCode()); // 通过设备编码先查询

            if (indexType.equals("stationType")){
                // 收费站ip 或者CODE查询
                OdsSzdnTollStationIp stationIpBO = null;

                // 从位置信息
                if (CommonUtil.isNotBlank(devLocatCode)) {
                    stationIpBO = szdnTollMap.get(devLocatCode);
                }

                // 从设备id拿
                if (null == stationIpBO) {
                    // 从设备id拿
                    if (CommonUtil.isNotBlank(devCodeId)) {
                        stationIpBO = szdnTollMap.get(devCodeId);
                    }
                }

                // 从当前位置拿
                if (null == stationIpBO) {
                    if (CommonUtil.isNotBlank(locationCode)) {
                        stationIpBO = szdnTollMap.get(locationCode);
                    }

                }


                if (null != stationIpBO) {
                   /* trailBo.setStationIpBO(stationIpBO);
                    trailBo.setLocationFlag("1"); // 有数据*/

                    trailBo.setDevCode(stationIpBO.getTollCode()); // 设备编号
                    trailBo.setDevName(stationIpBO.getTollName());  // 设备名称

                    OdsSzdnToll odsSzdnToll = stationIpBO.getOdsSzdnToll();
                    if (null != odsSzdnToll) {

                        if (null == lon) {
                            // 经度
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLongitude())) {
                                trailBo.setLon(new BigDecimal(odsSzdnToll.getLongitude()));
                            }
                        }

                        if (null == lat) {
                            // 经度
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLatitude())) {
                                trailBo.setLat(new BigDecimal(odsSzdnToll.getLatitude()));
                            }
                        }

                        if (CommonUtil.isBlank(roadCode)){
                            // 路线编号
                            trailBo.setRoadCode(CommonUtil.isNull(odsSzdnToll.getRoadCode()));
                        }

                        if (CommonUtil.isBlank(sectionCode)){
                            // 路段
                            trailBo.setSectionCode(CommonUtil.isNull(odsSzdnToll.getSectionCode()));
                        }

                        if (CommonUtil.isBlank(pileno)){
                            // 桩号
                            trailBo.setPileno(CommonUtil.isNull(odsSzdnToll.getPileNo()));
                        }

                        // trailBo.setDirection(odsSzdnToll.getDirection()); // 方向

                    }
                }

            }else  if (indexType.equals("gantryType")){
                // 门架ip
                OdsSzdnGantryIp  gantryIpBO = null;

                // 从位置信息
                if (CommonUtil.isNotBlank(devLocatCode)) {
                    gantryIpBO = szdnGantryMap.get(devLocatCode);
                }

                // 从设备id拿
                if (null == gantryIpBO) {
                    // 从设备id拿
                    if (CommonUtil.isNotBlank(devCodeId)) {
                        gantryIpBO = szdnGantryMap.get(devCodeId);
                    }
                }

                // 从当前位置拿
                if (null == gantryIpBO) {
                    if (CommonUtil.isNotBlank(locationCode)) {
                        gantryIpBO = szdnGantryMap.get(locationCode);
                    }

                }


                if (null != gantryIpBO) {
                      /*  trailBo.setGantryIpBO(gantryIpBO);
                        trailBo.setLocationFlag("1"); // 有数据*/

                    trailBo.setDevCode(gantryIpBO.getGantryCode()); // 设备编号
                    trailBo.setDevName(gantryIpBO.getGantryName());  // 设备名称

                    OdsSzdnGantry odsSzdnGantry = gantryIpBO.getOdsSzdnGantry();
                    if (null != odsSzdnGantry) {

                        if (null == lon) {
                            // 经度
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                                trailBo.setLon(new BigDecimal(odsSzdnGantry.getLon())); // 经度
                            }
                        }

                        if (null == lat) {
                            // 经度
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                                trailBo.setLat(new BigDecimal(odsSzdnGantry.getLat())); // 经度
                            }
                        }

                        if (CommonUtil.isBlank(roadCode)){
                            // 路线编号
                            trailBo.setRoadCode(CommonUtil.isNull(odsSzdnGantry.getRoadCode()));
                        }

                        if (CommonUtil.isBlank(sectionCode)){
                            // 路段编号
                            trailBo.setSectionCode(CommonUtil.isNull(odsSzdnGantry.getSectionCode()));
                        }

                        if (CommonUtil.isBlank(pileno)){
                            // 桩号
                            trailBo.setPileno(CommonUtil.isNull(odsSzdnGantry.getPileNo())); // 桩号
                        }


                        trailBo.setDirection(odsSzdnGantry.getDirection()); // 方向

                        // 虚拟门架
                        trailBo.setIsVirtual(odsSzdnGantry.getIsVirtual());

                    }
                }

                // 无 IP 门架兜底：ods_szdn_gantry_ip 缺失时按 gantry:<code>/devCode/locationId 查门架主表
                if (null == gantryIpBO || CommonUtil.isBlank(trailBo.getDevName())) {
                    OdsSzdnGantry masterGantry = null;
                    if (CommonUtil.isNotBlank(locationCode) && locationCode.indexOf(':') > 0) {
                        String prefix = locationCode.substring(0, locationCode.indexOf(':'));
                        if ("gantry".equals(prefix) || "gantryid".equals(prefix) || "bwlocation".equals(prefix)) {
                            masterGantry = gantryCodeMap.get(locationCode.substring(locationCode.indexOf(':') + 1));
                        }
                    }
                    if (masterGantry == null && CommonUtil.isNotBlank(devCodeId)) {
                        masterGantry = gantryCodeMap.get(devCodeId);
                    }
                    if (masterGantry == null && CommonUtil.isNotBlank(trailBo.getLocationId())) {
                        masterGantry = gantryCodeMap.get(trailBo.getLocationId());
                    }
                    if (masterGantry != null) {
                        trailBo.setDevCode(masterGantry.getGantryCode());
                        trailBo.setDevName(masterGantry.getGantryName());
                        if (trailBo.getLon() == null && CommonUtil.isNotBlank(masterGantry.getLon())) {
                            trailBo.setLon(new BigDecimal(masterGantry.getLon()));
                        }
                        if (trailBo.getLat() == null && CommonUtil.isNotBlank(masterGantry.getLat())) {
                            trailBo.setLat(new BigDecimal(masterGantry.getLat()));
                        }
                        if (CommonUtil.isBlank(trailBo.getRoadCode())) {
                            trailBo.setRoadCode(CommonUtil.isNull(masterGantry.getRoadCode()));
                        }
                        if (CommonUtil.isBlank(trailBo.getSectionCode())) {
                            trailBo.setSectionCode(CommonUtil.isNull(masterGantry.getSectionCode()));
                        }
                        if (CommonUtil.isBlank(trailBo.getPileno())) {
                            trailBo.setPileno(CommonUtil.isNull(masterGantry.getPileNo()));
                        }
                        trailBo.setDirection(masterGantry.getDirection());
                        trailBo.setIsVirtual(masterGantry.getIsVirtual());
                    }
                }
            }else  if (indexType.equals("service_area")){
                // log.info("轨迹点服务区的地址："+locationCode);
                // 服务区
                locationCode = locationCode.replaceAll("devip:","serviceip:");
                if (locationMap.containsKey(locationCode)){
                    // log.info("找到服务区："+locationCode);
                    ZdataLocationDict locationDict = locationMap.get(locationCode);

                    trailBo.setDevCode(locationDict.getStandardCode()); // 设备编号
                    trailBo.setDevName(locationDict.getName());  // 设备名称

                    // 经度
                    if (null != locationDict.getLongitude()) {
                        trailBo.setLon(locationDict.getLongitude());
                    }

                    // 经度
                    if (null != locationDict.getLatitude()) {
                        trailBo.setLat(locationDict.getLatitude());
                    }

                    // 路线编号
                    trailBo.setRoadCode(CommonUtil.isNull(locationDict.getRoadcode()));

                    // 路段
                    trailBo.setSectionCode(CommonUtil.isNull(locationDict.getSectioncode()));

                    // 桩号
                    trailBo.setPileno(CommonUtil.isNull(locationDict.getPileNo()));

                    trailBo.setDirection(locationDict.getDirection()); // 方向

                   /* if (null == lon) {

                    }

                    if (null == lat) {

                    }

                    if (CommonUtil.isBlank(roadCode)){

                    }

                    if (CommonUtil.isBlank(sectionCode)){

                    }

                    if (CommonUtil.isBlank(pileno)){

                    }
*/


                }

            }

            // 设备名称没有默认位置信息--------------
            if (CommonUtil.isBlank(trailBo.getDevName())){
                trailBo.setDevName(CommonUtil.isNull(locationCode).replaceAll("serviceip:",""));
            }

        }


        tracks.setFirtStationCode(firtStationCode);
        tracks.setFirtStationName(firtStationName);
        tracks.setFirtStationTime(firtStationTime);
        tracks.setPlateColor(plateColor);
        tracks.setCarType(carType);
        tracks.setCarVehicle(carVehicle);
        tracks.setCarNum(carNum);
        tracks.setPassType(passType);


        //  -------------------------获取起点 终点 的经纬度
        List<TrailBo> jwdList = new ArrayList<TrailBo>();
        if (null != josnList && josnList.size() > 0) {
            for (TrailBo trailBo : josnList) {
                if (null != trailBo.getLon() && null != trailBo.getLat()) {
                    jwdList.add(trailBo);
                }
            }
        }


        if(CommonUtil.isNull(tracks.getFlag()).equals("currentTrack")){
            // 实时轨迹
            if (null != jwdList && jwdList.size() > 0) {
                TrailBo firstTrailBo = jwdList.get(0);

                tracks.setEntollstationid(CommonUtil.isNull(firstTrailBo.getDevCode()));
                tracks.setEntollstationname(CommonUtil.isNull(firstTrailBo.getDevName()));
                tracks.setStartLon(CommonUtil.isNull(firstTrailBo.getLon())); // 经度
                tracks.setStratLat(CommonUtil.isNull(firstTrailBo.getLat())); // 经度

                if (jwdList.size() > 1) {
                    TrailBo endTrailBo = jwdList.get(jwdList.size() - 1);
                    tracks.setExtollstationid(CommonUtil.isNull(endTrailBo.getDevCode()));
                    tracks.setExtollstationname(CommonUtil.isNull(endTrailBo.getDevName()));
                    tracks.setEndLon(CommonUtil.isNull(endTrailBo.getLon())); // 经度
                    tracks.setEndLat(CommonUtil.isNull(endTrailBo.getLat())); // 经度
                }
            }
        }else{
            // 历史轨迹：
            String firstCode = CommonUtil.isNull(tracks.getEntollstationid()); // 入口收费站编号
            String firstName = CommonUtil.repalaceSzdnTollName(tracks.getEntollstationname()); // 入口收费站名称
            String endCode = CommonUtil.isNull(tracks.getExtollstationid()); // 出口收费站编号
            String endName = CommonUtil.repalaceSzdnTollName(tracks.getExtollstationname()); // 出口收费站名称


            if (CommonUtil.isNotBlank(firstCode)){
                // 收费站ip
                if (odsSzdnTollMap.containsKey(firstCode)){
                    OdsSzdnToll odsSzdnToll = odsSzdnTollMap.get(firstCode);
                    if (null != odsSzdnToll) {
                        if (CommonUtil.isNotBlank(odsSzdnToll.getLongitude())) {
                            tracks.setStartLon(odsSzdnToll.getLongitude()); // 经度
                        }
                        if (CommonUtil.isNotBlank(odsSzdnToll.getLatitude())) {
                            tracks.setStratLat(odsSzdnToll.getLatitude()); // 经度
                        }
                        tracks.setEntollstationid(CommonUtil.isNull(odsSzdnToll.getTollCode()));
                    }
                }else {
                    // 门架
                    if (szdnGantryMap.containsKey(firstCode)){
                        OdsSzdnGantryIp  gantryIpBO = szdnGantryMap.get(firstCode);
                        OdsSzdnGantry odsSzdnGantry = gantryIpBO.getOdsSzdnGantry();
                        if (null != odsSzdnGantry) {
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                                tracks.setStartLon(odsSzdnGantry.getLon()); // 经度
                            }
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                                tracks.setStratLat(odsSzdnGantry.getLat()); // 经度
                            }
                        }
                    }
                }
            }

            // --------- 如果拿不到就根据名称来拿
            if (CommonUtil.isBlank(tracks.getStartLon())){
                if (CommonUtil.isNotBlank(firstName)){
                    // 收费站ip
                    if (szdnTollMap.containsKey(firstName)){
                        OdsSzdnTollStationIp stationIpBO = szdnTollMap.get(firstName);
                        OdsSzdnToll odsSzdnToll = stationIpBO.getOdsSzdnToll();
                        if (null != odsSzdnToll) {
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLongitude())) {
                                tracks.setStartLon(odsSzdnToll.getLongitude()); // 经度
                            }
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLatitude())) {
                                tracks.setStratLat(odsSzdnToll.getLatitude()); // 经度
                            }
                        }
                        tracks.setEntollstationid(CommonUtil.isNull(stationIpBO.getTollCode()));
                    }else {
                        // 门架
                        if (szdnGantryMap.containsKey(firstName)){
                            OdsSzdnGantryIp  gantryIpBO = szdnGantryMap.get(firstName);
                            OdsSzdnGantry odsSzdnGantry = gantryIpBO.getOdsSzdnGantry();
                            if (null != odsSzdnGantry) {
                                if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                                    tracks.setStartLon(odsSzdnGantry.getLon()); // 经度
                                }
                                if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                                    tracks.setStratLat(odsSzdnGantry.getLat()); // 经度
                                }
                            }
                            tracks.setEntollstationid(CommonUtil.isNull(gantryIpBO.getGantryCode()));
                        }
                    }

                }
            }


            if (CommonUtil.isNotBlank(endCode)){
                // 收费站ip
                if (odsSzdnTollMap.containsKey(endCode)){
                    OdsSzdnToll odsSzdnToll = odsSzdnTollMap.get(endCode);
                    if (null != odsSzdnToll) {
                        if (CommonUtil.isNotBlank(odsSzdnToll.getLongitude())) {
                            tracks.setEndLon(odsSzdnToll.getLongitude()); // 经度
                        }
                        if (CommonUtil.isNotBlank(odsSzdnToll.getLatitude())) {
                            tracks.setEndLat(odsSzdnToll.getLatitude()); // 经度
                        }
                        tracks.setExtollstationid(CommonUtil.isNull(odsSzdnToll.getTollCode()));
                    }
                }else {
                    // 门架
                    if (szdnGantryMap.containsKey(endCode)){
                        OdsSzdnGantryIp  gantryIpBO = szdnGantryMap.get(endCode);
                        OdsSzdnGantry odsSzdnGantry = gantryIpBO.getOdsSzdnGantry();
                        if (null != odsSzdnGantry) {
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                                tracks.setEndLon(odsSzdnGantry.getLon()); // 经度
                            }
                            if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                                tracks.setEndLat(odsSzdnGantry.getLat()); // 经度
                            }
                        }
                    }
                }
            }

            // --------- 如果拿不到就根据名称来拿
            if (CommonUtil.isBlank(tracks.getEndLon())){
                if (CommonUtil.isNotBlank(endName)){
                    // 收费站ip
                    if (szdnTollMap.containsKey(endName)){
                        OdsSzdnTollStationIp stationIpBO = szdnTollMap.get(endName);
                        OdsSzdnToll odsSzdnToll = stationIpBO.getOdsSzdnToll();
                        if (null != odsSzdnToll) {
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLongitude())) {
                                tracks.setEndLon(odsSzdnToll.getLongitude()); // 经度
                            }
                            if (CommonUtil.isNotBlank(odsSzdnToll.getLatitude())) {
                                tracks.setEndLat(odsSzdnToll.getLatitude()); // 经度
                            }
                        }
                        tracks.setExtollstationid(CommonUtil.isNull(stationIpBO.getTollCode()));
                    }else {
                        // 门架
                        if (szdnGantryMap.containsKey(endName)){
                            OdsSzdnGantryIp  gantryIpBO = szdnGantryMap.get(endName);
                            OdsSzdnGantry odsSzdnGantry = gantryIpBO.getOdsSzdnGantry();
                            if (null != odsSzdnGantry) {
                                if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                                    tracks.setEndLon(odsSzdnGantry.getLon()); // 经度
                                }
                                if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                                    tracks.setEndLat(odsSzdnGantry.getLat()); // 经度
                                }
                            }
                            tracks.setExtollstationid(CommonUtil.isNull(gantryIpBO.getGantryCode()));
                        }
                    }
                }
            }

            // 如果获取的经纬度为空的话
           /* if (CommonUtil.isBlank(tracks.getStartLon())){
                if (null != jwdList && jwdList.size() > 0) {
                    TrailBo firstTrailBo = jwdList.get(0);
                    tracks.setStartLon(CommonUtil.isNull(firstTrailBo.getLon())); // 经度
                    tracks.setStratLat(CommonUtil.isNull(firstTrailBo.getLat())); // 经度
                }
            }

            if (CommonUtil.isBlank(tracks.getEndLon())){
                if (null != jwdList && jwdList.size() > 1) {
                    TrailBo endTrailBo = jwdList.get(jwdList.size() - 1);
                    tracks.setEndLon(CommonUtil.isNull(endTrailBo.getLon())); // 经度
                    tracks.setEndLat(CommonUtil.isNull(endTrailBo.getLat())); // 经度
                }
            }*/

        }


        if (CommonUtil.isNotBlank(tracks.getStartLon())){
            tracks.setStartLonDec(new BigDecimal(tracks.getStartLon()));
        }
        if (CommonUtil.isNotBlank(tracks.getStratLat())){
            tracks.setStratLatDec(new BigDecimal(tracks.getStratLat()));
        }
        if (CommonUtil.isNotBlank(tracks.getEndLon())){
            tracks.setEndLonDec(new BigDecimal(tracks.getEndLon()));
        }
        if (CommonUtil.isNotBlank(tracks.getEndLat())){
            tracks.setEndLatDec(new BigDecimal(tracks.getEndLat()));
        }

        trailInfo.setTracks(tracks);
        trailInfo.setTrailList(josnList);

        return trailInfo;
    }

    /**
     * 获取抓拍对象
     * @param trailBo
     * @return
     */
    public TrailBo getByTrailBo(TrailBo trailBo) {

        if (null == trailBo) {
            return new TrailBo();
        }

        String borderWeighingCaptureUUids = ""; // 省界称重
        String gantryCaptureUUids = ""; // 门架抓拍
        String provCaptureUUids = ""; // 省界抓拍
        String serviceAreaCaptureUUids = ""; // 服务区抓拍
        String stationCaptureUUids = ""; // 收费站抓拍
        String feeRecordUUids = ""; // 卡口流水
        String feeStationEnterUUids = ""; // 收费站入口流水
        String feeStationExitUUids = ""; // 收费站出口流水

        String captureTime = CommonUtil.isNull(trailBo.getCaptureTime());
        String applyTime1 = "";
        String applyTime2 = "";
        if (CommonUtil.isNotBlank(captureTime)) {
            // 获取开始时间
            SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd");
            try {
                Date captureTimeDate1 = format2.parse(captureTime);
                String baseQueryTime = format2.format(captureTimeDate1);
                applyTime1 = baseQueryTime + " 00:00:00";
                applyTime2 = baseQueryTime + " 23:59:59";
            }catch (Exception e){

                log.info("日期解析失败------------"+e.toString());
            }
        }


        String stateType = CommonUtil.isNull(trailBo.getStateType());
        String pointUuid = trailBo.getPointUuid();

        switch (stateType) {
            case BORDER_WEIGHING_CAPTURE:
                // 省界称重
                borderWeighingCaptureUUids += pointUuid + ",";
                break;
            case GANTRY_CAPTURE:
                // 门架抓拍
                gantryCaptureUUids += pointUuid + ",";
                break;
            case PROV_CAPTURE:
                // 省界抓拍
                provCaptureUUids += pointUuid + ",";
                break;
            case SERVICE_AREA_CAPTURE:
                // 服务区抓拍
                serviceAreaCaptureUUids += pointUuid + ",";
                break;
            case STATION_CAPTURE:
                // 收费站抓拍
                stationCaptureUUids += pointUuid + ",";
                break;
            case FeeRecord:
                // 卡口流水（67 号标识契约：收费三表 pointUuid=cid，已建 cid 唯一索引可回查）
                feeRecordUUids += pointUuid + ",";
                break;
            case FeeStationEnter:
                // 收费站入口流水
                feeStationEnterUUids += pointUuid + ",";
                break;
            case FeeStationExit:
                // 收费站出口流水
                feeStationExitUUids += pointUuid + ",";
                break;
        }


        // 省界称重
        Map<String, OdsSzdnProvinceBorderVehicleWeightNewstructure> weightNewstructureMap = new HashMap<>();
        borderWeighingCaptureUUids = CommonUtil.deleteEnd(borderWeighingCaptureUUids);
        if (CommonUtil.isNotBlank(borderWeighingCaptureUUids)) {
            weightNewstructureMap = provinceBorderVehicleWeightNewstructureService.selectOdsSzdnProvinceBorderVehicleWeightNewstructureByQueryUuids(borderWeighingCaptureUUids);
        }

        // 门架抓拍
        Map<String, OdsRtSzdnSnapshotFlowAddcode> snapshotFlowAddcodeMap = new HashMap<>();
        gantryCaptureUUids = CommonUtil.deleteEnd(gantryCaptureUUids);
        if (CommonUtil.isNotBlank(gantryCaptureUUids)) {
            snapshotFlowAddcodeMap = snapshotFlowAddcodeService.selectOdsRtSzdnSnapshotFlowAddcodeByQueryUuids(gantryCaptureUUids,applyTime1,applyTime2);
        }

        // 省界抓拍
        Map<String, OdsRtSzdnSnapshotFlowProvcaptureAddcode> provcaptureAddcodeMap = new HashMap<>();
        provCaptureUUids = CommonUtil.deleteEnd(provCaptureUUids);
        if (CommonUtil.isNotBlank(provCaptureUUids)) {
            provcaptureAddcodeMap = provcaptureAddcodeService.selectOdsRtSzdnSnapshotFlowProvcaptureAddcodeByQueryUuids(provCaptureUUids);
        }

        // 服务区抓拍
        Map<String, OdsCxztFwqclls> fwqcllsMap = new HashMap<>();
        serviceAreaCaptureUUids = CommonUtil.deleteEnd(serviceAreaCaptureUUids);
        if (CommonUtil.isNotBlank(serviceAreaCaptureUUids)) {
            fwqcllsMap = fwqcllsService.selectOdsCxztFwqcllsByQueryUuids(serviceAreaCaptureUUids);
        }

        // 收费站抓拍
        Map<String, OdsRtSzdnSnapshotFlowStationcaptureAddcode> stationcaptureAddcodeMap = new HashMap<>();
        stationCaptureUUids = CommonUtil.deleteEnd(stationCaptureUUids);
        if (CommonUtil.isNotBlank(stationCaptureUUids)) {
            stationcaptureAddcodeMap = stationcaptureAddcodeService.selectOdsRtSzdnSnapshotFlowStationcaptureAddcodeByQueryUuids(stationCaptureUUids,applyTime1,applyTime2);
        }

        // 卡口流水
        Map<String, OdsLwzxsfsjFeeRecords01> feeRecordMap = new HashMap<>();
        feeRecordUUids = CommonUtil.deleteEnd(feeRecordUUids);
        if (CommonUtil.isNotBlank(feeRecordUUids)) {
            feeRecordMap = feeRecords01Service.selectOdsLwzxsfsjFeeRecords01ByQueryUuids(feeRecordUUids,applyTime1,applyTime2);
        }


        // 收费站入口流水
        Map<String, OdsLwzxsfsjFeeStationEnter01> feeStationEnterMap = new HashMap<>();
        feeStationEnterUUids = CommonUtil.deleteEnd(feeStationEnterUUids);
        if (CommonUtil.isNotBlank(feeStationEnterUUids)) {
            feeStationEnterMap = feeStationEnter01Service.selectOdsLwzxsfsjFeeStationEnter01ByQueryUuids(feeStationEnterUUids);
        }

        // 收费站入口流水
        Map<String, OdsLwzxsfsjFeeStationExit01> feeStationExitMap = new HashMap<>();
        feeStationExitUUids = CommonUtil.deleteEnd(feeStationExitUUids);
        if (CommonUtil.isNotBlank(feeStationExitUUids)) {
            feeStationExitMap = feeStationExit01Service.selectOdsLwzxsfsjFeeStationExit01ByQueryUuids(feeStationExitUUids);
        }

     /*   // 收费站ip
        Map<String, OdsSzdnTollStationIp> szdnTollMap = odsSzdnTollStationIpService.selectStationIpMap();

        // 门架IP
        Map<String, OdsSzdnGantryIp> szdnGantryMap = odsSzdnGantryIpService.selectOdsSzdnGantryIpMap();

        // 位置信息
        Map<String,ZdataLocationDict> locationMap = zdataLocationDictService.getRedisList();

        //服务区信息
        Map<String, DwdLcztFwqjcxx> serviceNameMap = fwqjcxxService.getServiceNameMap(); */


        switch (stateType) {
            case BORDER_WEIGHING_CAPTURE:
                // 省界称重
                if (weightNewstructureMap.containsKey(pointUuid)){
                    OdsSzdnProvinceBorderVehicleWeightNewstructure  borderWeighingCaptureBO = weightNewstructureMap.get(pointUuid);

                    // 抓拍照片
                    String imagesStr = CommonUtil.isNull(borderWeighingCaptureBO.getWeighingImagesArry());
                    if (CommonUtil.isNotBlank(imagesStr)){
                        String imagesSrc = "";
                        JSONArray imgesJsonArray = JSON.parseArray(imagesStr);
                        for (int zz = 0; zz < imgesJsonArray.size(); zz++) {
                            JSONObject imageTempJosn = imgesJsonArray.getJSONObject(zz);
                            if (null !=imageTempJosn){
                                String tempImageSrc = CommonUtil.isNull(imageTempJosn.getString("snapPicturePath"));
                                if (CommonUtil.isNotBlank(tempImageSrc)){
                                    imagesSrc += tempImageSrc +",";
                                }
                            }
                        }
                        trailBo.setImagesArry(CommonUtil.deleteEnd(imagesSrc)); // 抓拍照片
                    }
                }
                break;
            case GANTRY_CAPTURE:
                if (snapshotFlowAddcodeMap.containsKey(pointUuid)){
                    OdsRtSzdnSnapshotFlowAddcode  gantryCaptureBO = snapshotFlowAddcodeMap.get(pointUuid);
                    trailBo.setImagesArry(gantryCaptureBO.getSnappicturepath()); // 抓拍照片

                    // 车牌颜色
                    trailBo.setPlatecolor(CommonUtil.isNull(gantryCaptureBO.getPlatecolor()));
                }
                break;
            case PROV_CAPTURE:
                // 省界抓拍
                if (provcaptureAddcodeMap.containsKey(pointUuid)){
                    String imagesSrc = "";
                    OdsRtSzdnSnapshotFlowProvcaptureAddcode  provCaptureBO = provcaptureAddcodeMap.get(pointUuid);
                    // 车牌图路径
                    if (CommonUtil.isNotBlank(provCaptureBO.getPlateimage())){
                        imagesSrc += provCaptureBO.getPlateimage() +",";
                    }

                    // 车身图路径
                    if (CommonUtil.isNotBlank(provCaptureBO.getSideimage())){
                        imagesSrc += provCaptureBO.getSideimage() +",";
                    }

                    // 车头图路径
                    if (CommonUtil.isNotBlank(provCaptureBO.getHeadimage())){
                        imagesSrc += provCaptureBO.getHeadimage() +",";
                    }
                    trailBo.setImagesArry(CommonUtil.deleteEnd(imagesSrc)); // 抓拍照片
                }
                break;
            case SERVICE_AREA_CAPTURE:
                // 服务区抓拍
                if(fwqcllsMap.containsKey(pointUuid)) {
                    OdsCxztFwqclls fwqclls = fwqcllsMap.get(pointUuid);
                    String imagesSrc = "";
                    // 抓拍照片url
                    if (CommonUtil.isNotBlank(fwqclls.getTargetpicurl())){
                        imagesSrc += fwqclls.getTargetpicurl() +",";
                    }

                    // 车牌照片
                    if (CommonUtil.isNotBlank(fwqclls.getPlatepicurl())){
                        imagesSrc += fwqclls.getPlatepicurl() +",";
                    }

                    // 抓拍照片
                    trailBo.setImagesArry(CommonUtil.deleteEnd(imagesSrc)); // 抓拍照片

                }
                break;
            case STATION_CAPTURE:
                // 收费站抓拍
                if (stationcaptureAddcodeMap.containsKey(pointUuid)){
                    OdsRtSzdnSnapshotFlowStationcaptureAddcode  stationCapture = stationcaptureAddcodeMap.get(pointUuid);
                    trailBo.setImagesArry(stationCapture.getSnappicturepath()); // 抓拍照片
                }
                break;
            case FeeRecord:
                // 卡口流水
                if (feeRecordMap.containsKey(pointUuid)) {
                    OdsLwzxsfsjFeeRecords01 feeRecords = feeRecordMap.get(pointUuid);
                    trailBo.setDevCode(feeRecords.getGantryid()); // 设备编号
                    trailBo.setImagesArry(""); // 抓拍照片
                }
                break;
            case FeeStationEnter:
                // 收费站入口流水
                if (feeStationEnterMap.containsKey(pointUuid)) {
                    OdsLwzxsfsjFeeStationEnter01 feeStationEnter = feeStationEnterMap.get(pointUuid);
                    trailBo.setImagesArry(""); // 抓拍照片
                }

                break;
            case FeeStationExit:
                // 收费站出口流水
                if (feeStationExitMap.containsKey(pointUuid)) {
                    OdsLwzxsfsjFeeStationExit01 feeStationExit = feeStationExitMap.get(pointUuid);
                    trailBo.setImagesArry(""); // 抓拍照片
                }
                break;
        }

        // 图片替换----
        String imagesArry = CommonUtil.deleteEnd(trailBo.getImagesArry());
        trailBo.setImagesArry(CommonUtil.repalacePicUrl(imagesArry));

        return  trailBo;
    }



    /**
     * 同步可疑车俩
     *
     * @param carParaVO
     * @return
     */
    @Override
    public Map<ZdataTrailTracks, List<TrailBo>> syncSuspiciousCar(CarParaVO carParaVO) {
        return  new HashMap<>();
    }


    /**
     * 同步可疑车俩：定时
     * startNum : 起始页面 1  最后页面 10
     *
     * @return
     */
    public void syncSuspiciousCarQutaz(int startNum, int endNum) {

        Integer pageSize = 10;
        Integer starTime = 2;
        Integer endTime = 4;
        BigDecimal bite = new BigDecimal("0.3");  // 门架抓拍和流水抓拍占比

        int supoerMjnum = 5; // 跨省：同步可疑车辆门架抓拍数量5个以上
        int roadSupoerMjnum = 3; // 路段：门架抓拍数量和门架流水数量对比


        // -------------- 从缓存取得对应的配置
        String redisTimeValue = getConfigString(redisTimeKey); // 默认2天
        if (CommonUtil.isNotBlank(redisTimeValue)){
            starTime = Integer.parseInt(redisTimeValue);
            log.info("从缓存取得时间配置--------："+redisTimeValue);
        }

        String redisBiteValue = getConfigString(redisBiteKey); // 比例默认为0.3
        if (CommonUtil.isNotBlank(redisBiteValue)){
            bite = new BigDecimal(redisBiteValue);
            log.info("从缓存取得占比配置------："+bite);
        }

        String supoerMjnumValue = getConfigString(supoer_mjnum); // 比例默认为5
        if (CommonUtil.isNotBlank(supoerMjnumValue)){
            supoerMjnum = Integer.parseInt(supoerMjnumValue);
            log.info("从缓存取得跨省：门架抓拍数量------："+supoerMjnum);
        }

        String roadSupoeMjnumValue = getConfigString(road_supoer_mjnum); // 比例默认为3
        if (CommonUtil.isNotBlank(roadSupoeMjnumValue)){
            roadSupoerMjnum = Integer.parseInt(roadSupoeMjnumValue);
            log.info("从缓存路段：取得门架抓拍数量------："+roadSupoeMjnumValue);
        }

        // 判断节假日
        String jholidayTimeValue = getConfigString(jholiday_time); // 节假日
        log.info("从缓存路段：取得节假日------："+jholidayTimeValue);




        if (CommonUtil.isNull(isLocalhost).equals("local")) {
            log.info("本地配置------："+CommonUtil.isNull(isLocalhost));
            // 本地  分页1000条 30 到 1 天
            pageSize = 2000;
            endTime = starTime * 2;
           /* starTime = 1;
            endTime = 60;*/
        } else {
            log.info("生产配置------："+CommonUtil.isNull(isLocalhost));
            // 生产------------- 分页1000条 14 到 7 天
            pageSize = 2000;
            endTime = starTime * 2;
        }

        log.info("分页配置：" + pageSize + "--时间范围" + starTime + "到" + endTime);


        CarParaVO carParaVO = new CarParaVO();
        //----------7 到 14天
        carParaVO.setStarTime(starTime);
        carParaVO.setEndTime(endTime);


        List<OdsSzdnGantry>  gantryList = odsSzdnGantryService.getGantryRedis();
        Map<String,OdsSzdnGantry> gantryMao = new HashMap<>();
        for (OdsSzdnGantry rtnOdsSzdnGantry:gantryList){
            gantryMao.put(CommonUtil.isNull(rtnOdsSzdnGantry.getGantryCode()),rtnOdsSzdnGantry);
        }


        // 位置信息
        Map<String,ZdataLocationDict> locationMap = zdataLocationDictService.getRedisList();

        // 根据路段查询路线map
        Map<String, OdsSzdnSection> sectionMap = sectionService.getSectionMap();

        // 查询路段list
        List<OdsSzdnSection> sectionlist = sectionService.getSectionList();

        // 关注路段信息：不再写死泰赣路段，覆盖全部有效路段
        String indexSectionName = "关注路段"; // 屏蔽备注前缀
        Map<String,String> indexRoadCodeMap = new HashMap<>();
        List<String> sectionsQueryList = new ArrayList<>();
        for (OdsSzdnSection odsSzdnSection : sectionlist) {
            String roadCode = CommonUtil.isNull(odsSzdnSection.getRoadCode()); // 路线
            String sectionCode =  CommonUtil.isNull(odsSzdnSection.getSectionCode()); // 路段编码
            if (CommonUtil.isNotBlank(roadCode) && CommonUtil.isNotBlank(sectionCode)){
                sectionsQueryList.add(sectionCode);
                indexRoadCodeMap.put(sectionCode,roadCode);
            }
        }

        // 不限定单一路段：门架抓拍流水/门架交易流水按时间与车牌色查询全部路段
        List<String> sectionCodeList = new ArrayList<>();


        // -------可疑车辆存储时间
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String formattedDate = sdf.format(now);

        // -------获取当前时间的前2天
        Date currentDate = new Date();
        Calendar calendar = Calendar.getInstance();
        calendar.setTime(currentDate);
        calendar.add(Calendar.DAY_OF_MONTH, -starTime);
        Date twoDaysAgo = calendar.getTime();
        SimpleDateFormat sdf1 = new SimpleDateFormat("yyyy-MM-dd");
        String queryDate = sdf1.format(twoDaysAgo);

        String queryStartTime = queryDate + " 00:00:00";
        String queryEndTime = queryDate + " 23:59:59";
        log.info("查询时间范围" + queryStartTime + "到" + queryEndTime);


        // 门架抓拍流水（不限定黄色，蓝色/黄色/绿色等全部纳入可疑检测）
        OdsRtSzdnSnapshotFlowAddcode snapshotFlow = new OdsRtSzdnSnapshotFlowAddcode();
        snapshotFlow.setSectionList(sectionCodeList);
        snapshotFlow.setApplyTime1(queryStartTime);
        snapshotFlow.setApplyTime2(queryEndTime);


        // 门架交易流水（不按 vehicleplate 后缀颜色过滤，避免与抓拍车牌色口径不一致导致全量误判无费）
        OdsLwzxsfsjFeeRecords01 feeRecords01 = new OdsLwzxsfsjFeeRecords01();
        feeRecords01.setSectionList(sectionCodeList);
        feeRecords01.setInApplyTime1(queryStartTime);
        feeRecords01.setInApplyTime2(queryEndTime);


        // 是否不是节假日
        boolean isNotExitsjholidayFlag = true;
        if (jholidayTimeValue.indexOf(queryDate) > -1) {
            isNotExitsjholidayFlag = false;
        }


        for (int i = startNum; i <= endNum; i++) {
            // ----- 分页范围 ： 2000一次性查询
            carParaVO.setStartNum(pageSize);
            if (i > 1){
                Integer endRange = (i -1) * pageSize; // 当前页 -1
                carParaVO.setEndNum(endRange);
            }

            // 查询门架抓拍流水
            snapshotFlow.setStartNum(carParaVO.getStartNum());
            snapshotFlow.setEndNum(carParaVO.getEndNum());
            this.syncSnapshotFlow(snapshotFlow);


            // 门架交易流水
            feeRecords01.setStartNum(carParaVO.getStartNum());
            feeRecords01.setEndNum(carParaVO.getEndNum());
            this.syncFeeRecords(feeRecords01);


            // -------------轨迹点6000一次查询
            Integer pageSizeNew = 6000;
            carParaVO.setStartNum(pageSizeNew);
            if (i > 1){
                Integer endRange = (i -1) * pageSizeNew; // 当前页 -1
                carParaVO.setEndNum(endRange);
            }

            carParaVO.setApplyTime1(queryStartTime);
            carParaVO.setApplyTime2(queryEndTime);
            log.info("轨迹点SQL开始查询----------"+new Date());
            List<ZdataTrailTracks> carlistAll = zdataTrailTracksService.getLatestTrail(carParaVO);
            log.info("轨迹点SQL结束查询----------"+new Date()+"--数据："+carlistAll.size());



            // ---------------------------------- 跨省全程屏蔽
            List<ZdataTrailTracks> carlistQspb = new ArrayList<>();
            // ---------------------------------- 关注路段屏蔽
            List<ZdataTrailTracks> carlistLdpb = new ArrayList<>();

            for (ZdataTrailTracks zdataTrailTracksVo : carlistAll) {
                String trailtype = CommonUtil.isNull(zdataTrailTracksVo.getTrailtype());

                String firstCode = CommonUtil.isNull(zdataTrailTracksVo.getEntollstationid()); // 入口收费站编号
                String firstName = CommonUtil.repalaceSzdnTollName(zdataTrailTracksVo.getEntollstationname()); // 入口收费站名称
                String endCode = CommonUtil.isNull(zdataTrailTracksVo.getExtollstationid()); // 出口收费站编号
                String endName = CommonUtil.repalaceSzdnTollName(zdataTrailTracksVo.getExtollstationname()); // 出口收费站名称

                String carNo = CommonUtil.isNull(zdataTrailTracksVo.getPlateKey());

                // 外省进 外省出的车
                if (trailtype.equals("0") && firstName.indexOf("门架") > -1 && endName.indexOf("门架") > -1) {
                    if (isNotExitsjholidayFlag) {
                        carlistQspb.add(zdataTrailTracksVo);
                    }
                }else{
                    // 判断是否包含大广路段
                    String keyValue = zdataTrailTracksVo.getTrailPoints(); // 行驶轨迹
                    if (CommonUtil.isNotBlank(keyValue)) {
                        boolean exflag = false;
                        for (String sectionCodeValue: sectionsQueryList){
                            if (keyValue.indexOf(sectionCodeValue) > -1){
                                exflag = true;
                            }
                        }
                        if (exflag){
                            if (isNotExitsjholidayFlag) {
                                carlistLdpb.add(zdataTrailTracksVo);
                            }
                            TrailTracksVo trailTracksVo = new TrailTracksVo();
                            trailTracksVo.setPlateKey(carNo);
                            trailTracksVo.setEnterTime(zdataTrailTracksVo.getEnterTime());
                            trailTracksVo.setExitTime(zdataTrailTracksVo.getExitTime());

                            // 按照车牌存放当天轨迹
                            List<TrailTracksVo> keyList = new ArrayList<>();

                            String trailFittingRedisKey = this.trailFittingKey(formattedDate, carNo);
                            List<TrailTracksVo> oldFittingList = redisCache.getCacheObject(trailFittingRedisKey);
                            if (null != oldFittingList && oldFittingList.size() > 0) {
                                keyList = oldFittingList;
                            }
                            keyList.add(trailTracksVo);

                            redisCache.setCacheObject(trailFittingRedisKey, keyList);

                        }
                    }
                }
            }


            // ---------------------------------- 跨省全程屏蔽
            if (null != carlistQspb && carlistQspb.size() > 0) {
                for (ZdataTrailTracks tracks : carlistQspb) {
                    String carNo = CommonUtil.isNull(tracks.getPlateKey());
                    String keyValue = tracks.getTrailPoints(); // 行驶轨迹
                    String escapedType = "";
                    List<TrailBo> josnList = new ArrayList<TrailBo>();
                    if (CommonUtil.isNotBlank(keyValue)) {
                        josnList = this.getTrailBoList(keyValue);
                        tracks.setTrailPoints("");  // 行驶轨迹
                        // ---------------------------分析场景: 门架抓拍和流水抓拍 占比
                        int conutGantryCapture = 0;
                        int conutFeeRecord = 0;
                        for (TrailBo rtnTrailBo:josnList){
                            String stateType = CommonUtil.isNull(rtnTrailBo.getStateType());
                            if(stateType.equals(GANTRY_CAPTURE)){
                                // 门架抓拍
                                conutGantryCapture ++;
                            }else if(stateType.equals(FeeRecord)){
                                // 卡口流水
                                conutFeeRecord ++;
                            }
                        }

                        // ---------------屏蔽:
                        if (conutGantryCapture > supoerMjnum) {
                            String escapedTypeRemark = "";
                            boolean addFlag = false;
                            if (conutFeeRecord == 0) {
                                escapedTypeRemark = "跨省全程屏蔽：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord+"。";
                                addFlag = true;
                            }
                            if (addFlag) {
                                escapedType = Constants.escapedType_20;
                                tracks.setEscapedType(escapedType); // 屏蔽
                                tracks.setEscapedTypeRemark(escapedTypeRemark);
                                tracks.setEscapedTfcj("1");  // 逃费场景

                                TrailInfo trailInfo = this.changeData(tracks, josnList); // 获取设备的经纬度

                                // 判断门架抓拍是否经过了虚拟门架
                                if (this.getIsVirtualFlag(trailInfo.getTrailList())){
                                    // 车牌颜色
                                    tracks.setPlateColor(this.getPlateColor(trailInfo.getTrailList()));
                                    this.fillSuspiciousBaseFields(tracks, josnList, sectionMap, null);
                                    String segmentKey = carNo + "_" + CommonUtil.isNull(tracks.getUuid());
                                    trailInfo.setTrailUuid(segmentKey);

                                    String key = this.getSuspiciousKey(formattedDate, segmentKey);
                                    redisCache.setCacheObject(key, trailInfo);
                                }
                            }
                        }
                    }
                }
            }

            // ---------------------------------- 关注路段屏蔽
            if (null != carlistLdpb && carlistLdpb.size() > 0) {
                for (ZdataTrailTracks tracks : carlistLdpb) {
                    String carNo = CommonUtil.isNull(tracks.getPlateKey());
                    String keyValue = tracks.getTrailPoints(); // 行驶轨迹
                    String escapedType = "";
                    List<TrailBo> josnList = new ArrayList<TrailBo>();
                    if (CommonUtil.isNotBlank(keyValue)) {
                        josnList = this.getTrailBoList(keyValue);
                        tracks.setTrailPoints("");  // 行驶轨迹

                        // ---------------------------分析场景: 路段抓拍和流水抓拍 占比
                        int conutGantryCapture = 0;
                        int conutFeeRecord = 0;

                        for (TrailBo rtnTrailBo : josnList) {
                            String sectionCode = CommonUtil.isNull(rtnTrailBo.getSectionCode()); // 路段信息
                            String stateType = CommonUtil.isNull(rtnTrailBo.getStateType());
                            /*
                            String locationCode = CommonUtil.isNull(rtnTrailBo.getLocationCode()); // 设备IP地址
                            String devLocatCode = "";
                            if (locationMap.containsKey(locationCode)){
                                devLocatCode = CommonUtil.isNull(locationMap.get(locationCode).getStandardCode()); // 收费站/门架code
                            }*/

                            if (CommonUtil.isNotBlank(sectionCode)) {
                                if (indexRoadCodeMap.containsKey(sectionCode)) {
                                    if (stateType.equals(GANTRY_CAPTURE)) {
                                        // 门架抓拍
                                        conutGantryCapture++;

                                       /* boolean isNotXymjFlag = true;
                                        // 判断是否是虚拟门架---------
                                        if (CommonUtil.isNotBlank(devLocatCode)){
                                            // 找到门架信息
                                            if (gantryMao.containsKey(devLocatCode)){
                                                OdsSzdnGantry gantry = gantryMao.get(devLocatCode);
                                                if (CommonUtil.isNull(gantry.getIsVirtual()).equals("1")){
                                                    isNotXymjFlag = false;
                                                }
                                            }
                                        }
                                        if (isNotXymjFlag){
                                            // 门架抓拍
                                            conutGantryCapture++;
                                        }*/
                                    } else if (stateType.equals(FeeRecord)) {
                                        // 卡口流水
                                        conutFeeRecord++;
                                    }
                                }
                            }
                        }
                        // 该路段门架比例一定的数值--------- conutGantryCapture > 0 && conutGantryCapture > conutFeeRecord
                        if (conutGantryCapture > roadSupoerMjnum){
                           //  BigDecimal costBite = new BigDecimal(conutFeeRecord).divide(new BigDecimal(conutGantryCapture), 4, BigDecimal.ROUND_HALF_UP);
                            String escapedTypeRemark = "";
                            boolean addFlag = false;
                            if (conutFeeRecord == 0) {
                                String sectionRemarkName = resolveDominantSectionName(josnList, sectionMap, indexSectionName);
                                escapedTypeRemark = sectionRemarkName+"路段全程屏蔽：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易成功流水数量:" + conutFeeRecord+"。";
                                addFlag = true;
                            }

                           /* else{
                                if (bite.compareTo(costBite) >= 0){
                                    escapedTypeRemark = indexSectionName+"部分屏蔽：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord+"。";
                                    addFlag = true;
                                }
                            }*/

                            // 部分屏蔽：门架抓拍明显多于交易流水（差值≥3），恢复路段级部分屏蔽识别
                            if (!addFlag && conutFeeRecord > 0 && conutGantryCapture - conutFeeRecord >= 3) {
                                String sectionRemarkName = resolveDominantSectionName(josnList, sectionMap, indexSectionName);
                                escapedTypeRemark = sectionRemarkName + "路段部分屏蔽：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord + "。";
                                tracks.setEscapedTfcj("2");
                                addFlag = true;
                            }

                            if (addFlag) {
                                escapedType = Constants.escapedType_20;
                                tracks.setEscapedType(escapedType); // 屏蔽
                                tracks.setEscapedTypeRemark(escapedTypeRemark);
                                if (CommonUtil.isBlank(tracks.getEscapedTfcj())) {
                                    tracks.setEscapedTfcj("2");  // 路段屏蔽
                                }

                                TrailInfo trailInfo = this.changeData(tracks, josnList); // 获取设备的经纬度

                                // 判断门架抓拍是否经过了虚拟门架
                                if (this.getIsVirtualFlag(trailInfo.getTrailList())){
                                    // 车牌颜色
                                    tracks.setPlateColor(this.getPlateColor(trailInfo.getTrailList()));
                                    this.fillSuspiciousBaseFields(tracks, josnList, sectionMap, conutFeeRecord == 0 ? "无通行介质" : "CPC卡");
                                    String segmentKey = carNo + "_" + CommonUtil.isNull(tracks.getUuid());
                                    trailInfo.setTrailUuid(segmentKey);

                                    String key = this.getSuspiciousKey(formattedDate, segmentKey);
                                    redisCache.setCacheObject(key, trailInfo);
                                }

                            }
                        }
                    }
                }
            }

        }

    }


    /**
     * 同步可疑车俩：定时
     * startNum : 起始页面 1  最后页面 10
     *
     * @return
     */
    public void syncSuspiciousCarQutazNew(int startNum, int endNum) {

        Integer pageSize = 10;
        Integer starTime = 2;
        Integer endTime = 4;


        int supoerMjnum = 5; // 跨省：同步可疑车辆门架抓拍数量5个以上



        // -------------- 从缓存取得对应的配置
       /* String redisTimeValue = redisCache.getCacheObject(redisTimeKey); // 默认2天
        if (CommonUtil.isNotBlank(redisTimeValue)) {
            starTime = Integer.parseInt(redisTimeValue);
           // log.info("从缓存取得时间配置--------：" + redisTimeValue);
        }


        String supoerMjnumValue = redisCache.getCacheObject(supoer_mjnum); // 比例默认为5
        if (CommonUtil.isNotBlank(supoerMjnumValue)) {
            supoerMjnum = Integer.parseInt(supoerMjnumValue);
           // log.info("从缓存取得跨省：门架抓拍数量------：" + supoerMjnum);
        }*/


        // 判断节假日
        String jholidayTimeValue = "2025-01-01,2025-01-02,2025-01-03"; // 节假日
       // log.info("从缓存路段：取得节假日------：" + jholidayTimeValue);


        if (CommonUtil.isNull(isLocalhost).equals("local")) {
            log.info("本地配置------：" + CommonUtil.isNull(isLocalhost));
            // 本地  分页1000条 30 到 1 天
            pageSize = 6000;
            endTime = starTime * 2;
           /* starTime = 1;
            endTime = 60;*/
        } else {
            log.info("生产配置------：" + CommonUtil.isNull(isLocalhost));
            // 生产------------- 分页1000条 14 到 7 天
            pageSize = 6000;
            endTime = starTime * 2;
        }




        CarParaVO carParaVO = new CarParaVO();
        //----------7 到 14天
        carParaVO.setStarTime(starTime);
        carParaVO.setEndTime(endTime);


        // 门架
        List<OdsSzdnGantry> gantryList = odsSzdnGantryService.getGantryRedis();
        Map<String, OdsSzdnGantry> gantryMao = new HashMap<>();
        for (OdsSzdnGantry rtnOdsSzdnGantry : gantryList) {
            gantryMao.put(CommonUtil.isNull(rtnOdsSzdnGantry.getGantryCode()), rtnOdsSzdnGantry);
        }

        // 位置信息
        Map<String, ZdataLocationDict> locationMap = zdataLocationDictService.getRedisList();

        // 根据路段查询路线map
        Map<String, OdsSzdnSection> sectionMap = sectionService.getSectionMap();


        // -------可疑车辆存储时间
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String formattedDate = sdf.format(now);

        // -------获取当前时间的前2天
        Date currentDate = new Date();
        Calendar calendar = Calendar.getInstance();
        calendar.setTime(currentDate);
        calendar.add(Calendar.DAY_OF_MONTH, -starTime);
        Date twoDaysAgo = calendar.getTime();
        SimpleDateFormat sdf1 = new SimpleDateFormat("yyyy-MM-dd");
        String queryDate = sdf1.format(twoDaysAgo);

        String queryStartTime = queryDate + " 00:00:00";
        String queryEndTime = queryDate + " 23:59:59";
        log.info("查询时间范围" + queryStartTime + "到" + queryEndTime);




        // 是否不是节假日
        boolean isNotExitsjholidayFlag = true;
        if (jholidayTimeValue.indexOf(queryDate) > -1) {
            isNotExitsjholidayFlag = false;
        }


        for (int i = startNum; i <= endNum; i++) {

            SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
            Date queryStartDate = twoDaysAgo;
            try {
                queryStartDate = format2.parse(queryStartTime);
            } catch (Exception e) {
                e.printStackTrace();
                log.error("日期解析错误！"+queryStartTime);
            }

            // ----- 分页范围 ： 2000一次性查询
            carParaVO.setStartNum(pageSize);
            if (i > 1) {
                Integer endRange = (i - 1) * pageSize; // 当前页 -1
                carParaVO.setEndNum(endRange);
            }

            carParaVO.setApplyTime1(queryStartTime);
            carParaVO.setApplyTime2(queryEndTime);


            List<ZdataTrailTracks> carlistAll = new ArrayList<>();

            if(isNotExitsjholidayFlag){
                //--------- 有拟合轨迹的
                log.info("轨迹点开始------" + new Date() + "分页配置：" + carParaVO.getStartNum() + "到" + carParaVO.getEndNum());
                List<ZdataTrailTracks> carlistFittinglist = zdataTrailTracksService.getLatestTrail(carParaVO);
                log.info("轨迹点结束-----" + new Date() + "--数据：" + carlistFittinglist.size());
                for (ZdataTrailTracks zdataTrailTracksVo : carlistFittinglist) {
                    zdataTrailTracksVo.setFlag("1"); // 有的轨迹点
                    carlistAll.add(zdataTrailTracksVo);
                }


                // -------------沒有拟合轨迹的  4000一次查询
                Integer pageSizeNew = 4000;
                carParaVO.setStartNum(pageSizeNew);
                if (i > 1) {
                    Integer endRange = (i - 1) * pageSizeNew; // 当前页 -1
                    carParaVO.setEndNum(endRange);
                }
                log.info("不存在轨迹点开始---" + new Date()+"分页配置：" + carParaVO.getStartNum() + "到" + carParaVO.getEndNum());
                List<ZdataTrailTracks> carUnFittingList = zdataTrailTracksService.getUnFitting(carParaVO);
                log.info("不存在轨迹点结束----" + new Date() + "--数据：" + carUnFittingList.size());
                for (ZdataTrailTracks zdataTrailTracksVo : carUnFittingList) {
                    zdataTrailTracksVo.setUuid(StringUtils.getUUID());
                    zdataTrailTracksVo.setFlag("0"); // 沒有的轨迹点
                    carlistAll.add(zdataTrailTracksVo);
                }
            }



            List<String> feeRecordsUuidList = new ArrayList<>(); // 门架流水轨迹点


            // 符合业务的轨迹点
            List<ZdataTrailTracks> carlistRtn = new ArrayList<>();
            Map<String,OdsLwzxsfsjFeeRecords01> feeRecords01Map = new HashMap<>();

            for (ZdataTrailTracks tracks : carlistAll) {

                String uuid = CommonUtil.isNull(tracks.getUuid()); // 轨迹点id
                String keyValue = tracks.getTrailPoints(); // 行驶轨迹
                List<TrailBo> josnList = new ArrayList<TrailBo>();
                if (CommonUtil.isNotBlank(keyValue)) {
                    Date enterTime = tracks.getEnterTime();
                    if (null != enterTime) {
                        // 如果指定的时间 大于 轨迹开始时间的话
                        if (queryStartDate.getTime() > enterTime.getTime()){
                            queryStartDate = enterTime;
                        }
                    }
                    josnList = this.getTrailBoList(keyValue);
                    tracks.setTrailPoints(JSON.toJSONString(josnList));
                    boolean isNotXymjFlag = true;  // 是否不包含虚拟门架
                    int conutGantryCapture = 0;
                    for (TrailBo trailBo : josnList) {
                        String locationCode = CommonUtil.isNull(trailBo.getLocationCode()); // 设备IP地址
                        String stateType = CommonUtil.isNull(trailBo.getStateType());  // 流水来源类型标识:可作为维度字段，用于回溯数据来源、确定查找目标表
                        if (stateType.equals(GANTRY_CAPTURE)) {
                            // 门架抓拍
                            conutGantryCapture++;
                            if (CommonUtil.isNotBlank(locationCode)) {
                                if (locationMap.containsKey(locationCode)) {
                                    String devLocatCode = CommonUtil.isNull(locationMap.get(locationCode).getStandardCode()); // 收费站/门架code
                                    // 判断是否是虚拟门架---------
                                    if (CommonUtil.isNotBlank(devLocatCode)) {
                                        // 找到门架信息
                                        if (gantryMao.containsKey(devLocatCode)) {
                                            OdsSzdnGantry gantry = gantryMao.get(devLocatCode);
                                            if (CommonUtil.isNull(gantry.getIsVirtual()).equals("1")) {
                                                isNotXymjFlag = false;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 门架抓拍数量 > 5 并且没有经过虚拟门架
                    if (conutGantryCapture > supoerMjnum && isNotXymjFlag) {
                        for (TrailBo trailBo : josnList) {
                            String stateType = CommonUtil.isNull(trailBo.getStateType());  // 流水来源类型标识:可作为维度字段，用于回溯数据来源、确定查找目标表
                            String pointUuid = CommonUtil.isNull(trailBo.getPointUuid());
                            if (stateType.equals(FeeRecord)) {
                                if (CommonUtil.isNotBlank(pointUuid)){
                                    feeRecordsUuidList.add(pointUuid);
                                }
                            }
                        }
                        carlistRtn.add(tracks);
                    }
                }
            }

            OdsLwzxsfsjFeeRecords01 feeRecords01 = new OdsLwzxsfsjFeeRecords01();
            feeRecords01.setInApplyTime1(format2.format(queryStartDate));
            feeRecords01.setInApplyTime2(queryEndTime);

            if (feeRecordsUuidList.size() > 0) {
                int batchSize = 2000;
                if (feeRecordsUuidList.size() <= batchSize) {
                    //小于1000，
                    feeRecords01.setCidList(feeRecordsUuidList);
                    List<OdsLwzxsfsjFeeRecords01> feeRecords01List = this.queryFeeRecords01List(feeRecords01); // 查询数据
                    for (OdsLwzxsfsjFeeRecords01 rtnFeeRecords01 : feeRecords01List) {
                        feeRecords01Map.put(CommonUtil.isNull(rtnFeeRecords01.getCid()),rtnFeeRecords01);
                    }
                }else {
                    for (int yy = 0; yy < feeRecordsUuidList.size(); yy += batchSize) {
                        List<String> subList = feeRecordsUuidList.subList(yy, Math.min(yy + batchSize, feeRecordsUuidList.size()));
                        // 处理subList，例如保存到数据库或进行其他操作
                        feeRecords01.setCidList(subList);
                        List<OdsLwzxsfsjFeeRecords01> feeRecords01List = this.queryFeeRecords01List(feeRecords01); // 查询数据
                        for (OdsLwzxsfsjFeeRecords01 rtnFeeRecords01 : feeRecords01List) {
                            feeRecords01Map.put(CommonUtil.isNull(rtnFeeRecords01.getCid()),rtnFeeRecords01);
                        }
                    }
                }
            }

            // 生成可疑车辆
            this.separateUnfiitingList(carlistRtn,feeRecords01Map);

            // 执行完了 还原
            carlistRtn = new ArrayList<>();
            feeRecords01Map = new HashMap<>();


        }
    }

    /**
     * 历史轨迹查询
     * @param feeRecords01
     */
    private  List<OdsLwzxsfsjFeeRecords01> queryFeeRecords01List(OdsLwzxsfsjFeeRecords01 feeRecords01){
       //  log.info("门架流水开始------" + new Date() + "时间：" + feeRecords01.getInApplyTime1() + "到" +feeRecords01.getInApplyTime2()+" 轨迹点数量："+feeRecords01.getCidList().size());
        List<OdsLwzxsfsjFeeRecords01> feeRecords01List = feeRecords01Service.selectOdsLwzxsfsjFeeRecords01ListNew(feeRecords01);
        log.info("门架流水结束----" + new Date() + "--数据：" + feeRecords01List.size());
        return  feeRecords01List;
    }


    /**
     *  判断是否有虚拟门架
     *
     * @param trailList
     * @return
     */
    private boolean getIsVirtualFlag(List<TrailBo> trailList) {
        boolean isVirtualFlag = true;
        if (null != trailList && trailList.size() > 0) {
            for (TrailBo trailBo : trailList) {
                String stateType = CommonUtil.isNull(trailBo.getStateType());
                String isVirtual = CommonUtil.isNull(trailBo.getIsVirtual());
                if (stateType.equals(GANTRY_CAPTURE) && isVirtual.equals("1")) {
                    isVirtualFlag = false;
                }
            }
        }
        return isVirtualFlag;
    }


    /**
     * 获取车牌颜色
     *
     * @param trailList
     * @return
     */
    private String getPlateColor(List<TrailBo> trailList) {
        String plateColor = "";
        if (null != trailList && trailList.size() > 0) {
            int countNum = 0;
            for (TrailBo trailBo : trailList) {
                String stateType = CommonUtil.isNull(trailBo.getStateType());
                if (stateType.equals(GANTRY_CAPTURE)) {
                    // 查询第一个门架抓拍的车牌号
                    if (countNum == 0) {
                        TrailBo changeTrailBo = this.getByTrailBo(trailBo);
                        if (null != changeTrailBo) {
                            plateColor = CommonUtil.isNull(changeTrailBo.getPlatecolor());
                            return plateColor;
                        }
                    }
                    countNum++;
                }
            }
        }
        return plateColor;
    }

    /**
     * 查询车俩历史记录
     * @param carParaVO
     * @return
     */
    @Override
    public List<TrailInfo> carTrackQuery(CarParaVO carParaVO) {

        List<CarVO> carlistPara = carParaVO.getCarlist();
        if (null != carlistPara && carlistPara.size() > 0) {
            List<String> carNoList = carlistPara.stream().map(CarVO::getCarNo).collect(Collectors.toList());
            carParaVO.setCarNoList(carNoList);
        }
        List<ZdataTrailTracks> carlist = zdataTrailTracksService.getHistoryTrail(carParaVO);
        List<TrailInfo> rtnList = new ArrayList<>();
        if (null != carlist && carlist.size() > 0) {
            for (ZdataTrailTracks tracks : carlist) {
                String carNo = CommonUtil.isNull(tracks.getPlateKey());
                String keyValue = tracks.getTrailPoints(); // 行驶轨迹
                List<TrailBo> josnList = new ArrayList<TrailBo>();
                if (CommonUtil.isNotBlank(keyValue)) {
                    josnList = this.getTrailBoList(keyValue);
                    // tracks.setTrailPoints("");  // 行驶轨迹

                    TrailInfo trailInfo = this.changeData(tracks, josnList); // 获取设备的经纬度
                    trailInfo.setTrailUuid(carNo);
                    rtnList.add(trailInfo);
                }
            }
        }
        return rtnList;
    }

    /**
     * 轨迹查询 : 界面上查询-------------
     *
     * @param carParaVO
     * @return
     */
    public List<ZdataTrailTracks> carTrackQueryNew(CarParaVO carParaVO) {
        List<CarVO> carlistPara = carParaVO.getCarlist();
        if (null != carlistPara && carlistPara.size() > 0) {
            List<String> carNoList = carlistPara.stream().map(CarVO::getCarNo).collect(Collectors.toList());
            carParaVO.setCarNoList(carNoList);
        }
        List<ZdataTrailTracks> list = zdataTrailTracksService.getHistoryTrail(carParaVO);

        return list;
    }

    /**
     * dws josn2字符串转换
     * @param paraTrailPoints
     * @return
     */
    private String getTrailBoListString(String paraTrailPoints) {
        String trailPoints = CommonUtil.isNull(paraTrailPoints);
        if (CommonUtil.isNotBlank(trailPoints)) {
            trailPoints = trailPoints.replace("\\", "");
            trailPoints = trailPoints.replace("{\"{", "[{");
            trailPoints = trailPoints.replace("}\"}", "}]");
            trailPoints = trailPoints.replace("\",\"{", ",{");

            trailPoints = trailPoints.replace("ZdTrails:", "");
        }
        return trailPoints;
    }


    /**
     * 转josn
     * @param paraTrailPoints
     * @return
     */
    public List<TrailBo> getTrailBoList(String paraTrailPoints) {
        List<TrailBo> trailBoList = new ArrayList<>();
        String trailPoints = this.getTrailBoListString(paraTrailPoints);
        if (CommonUtil.isNotBlank(trailPoints) && !trailPoints.equals("{}")) {
            try {
                // 先转josn数组 然后循环 一个一个手动赋值
                JSONArray array = JSON.parseArray(trailPoints);
                SimpleDateFormat format1 = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss");
                SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
                for (Object o : array) {
                    JSONObject jsonObj = (JSONObject) o;
                    String captureTime = jsonObj.getString("captureTime");
                    String stateType = jsonObj.getString("stateType");
                    // 兼容 Flink trailpoints 中的 "ZdTrails:GantryCapture"/"ZdTrails:FeeRecord" 前缀，统一为短类型名
                    if (stateType != null && stateType.startsWith("ZdTrails:")) {
                        stateType = stateType.substring("ZdTrails:".length());
                    }
                    String platenumber = jsonObj.getString("platenumber");
                    String locationId = jsonObj.getString("locationId");
                    String locationCode = jsonObj.getString("locationCode");
                    String pointUuid = jsonObj.getString("pointUuid");
                    String sectionCode = jsonObj.getString("sectionCode");
                    String orgCode = jsonObj.getString("orgCode");
                    String pileNo = jsonObj.getString("pileNo");
                    String lon = jsonObj.getString("lon");
                    String lat = jsonObj.getString("lat");
                    TrailBo trailBo = new TrailBo();
                    captureTime = CommonUtil.isNull(captureTime);
                    if (captureTime.indexOf("T") > -1) {
                        Date dateTime = format1.parse(captureTime);
                        // 步骤2：使用DateTimeFormatter转字符串
                        String formattedDateStr = format2.format(dateTime);
                        trailBo.setCaptureTime(formattedDateStr);
                    }
                    trailBo.setStateType(stateType);
                    trailBo.setPlatenumber(platenumber);
                    trailBo.setLocationId(locationId);
                    trailBo.setLocationCode(locationCode);
                    trailBo.setPointUuid(pointUuid);
                    trailBo.setSectionCode(sectionCode);
                    trailBo.setOrgCode(orgCode);
                    trailBo.setPileno(pileNo);
                    if(CommonUtil.isNotBlank(lon)) {
                        trailBo.setLon(new BigDecimal(lon));
                    }
                    if(CommonUtil.isNotBlank(lat)) {
                        trailBo.setLat(new BigDecimal(lat));
                    }
                    trailBoList.add(trailBo);
                }
            } catch (Exception e) {
                e.printStackTrace();
                log.error("解析错误！"+trailPoints);
            }
        }
        List<TrailBo>  rtnList = this.mapTrailBoList(trailBoList);

        return rtnList;
    }

    /**
     * 处理 : 合并门架抓拍和收费站抓拍流水------
     *
     * @param trailBoList
     * @return
     */
    private List<TrailBo> mapTrailBoList(List<TrailBo> trailBoList){
        List<TrailBo> mapList = new ArrayList<>();

        // 按照时间排序----------
       /* if (null != trailBoList && trailBoList.size() > 0){
            trailBoList =  trailBoList.stream().sorted(Comparator.comparing(TrailBo::getCaptureTime))
                    .collect(Collectors.toList());
        }*/

        // 去掉重合的
        SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
        long threeMinutesInMillis = 4 * 60 * 1000; // 三分钟转换为毫秒

        Map<String,TrailBo> map = new HashMap<String,TrailBo>();
        if (null != trailBoList && trailBoList.size() > 0){
            for (TrailBo trailBo : trailBoList) {
                String stateType = CommonUtil.isNull(trailBo.getStateType()); // 类型
                String locationCode = CommonUtil.isNull(trailBo.getLocationCode()); // 设备IP地址
                String captureTime = CommonUtil.isNull(trailBo.getCaptureTime()); // 抓拍时间
                String imagesArry = CommonUtil.deleteEnd(trailBo.getImagesArry()); // 抓拍图片
                String mapKey = stateType + locationCode;
                if (map.containsKey(mapKey)){
                    TrailBo trailBoTemp = map.get(mapKey);
                    String captureTimeTemp = CommonUtil.isNull(trailBoTemp.getCaptureTime());
                    if (CommonUtil.isNotBlank(captureTime) && CommonUtil.isNotBlank(captureTimeTemp)){
                        try {
                            Date captureTimeDate1 = format2.parse(captureTime);
                            Date captureTimeDate2 = format2.parse(captureTimeTemp);
                            long diff = Math.abs(captureTimeDate2.getTime() - captureTimeDate1.getTime());
                            if (diff > threeMinutesInMillis) {
                                mapList.add(trailBo);
                            }else{
                                // 抓拍图片累加--------------
                                String imagesArryTemp = CommonUtil.deleteEnd(trailBoTemp.getImagesArry());
                                if (!imagesArry.equals("")){
                                    if (imagesArryTemp.equals("")) {
                                        trailBoTemp.setImagesArry(imagesArry);
                                    } else {
                                        trailBoTemp.setImagesArry(imagesArryTemp + "," + imagesArry);
                                    }
                                }
                            }
                        }catch (Exception e){
                            mapList.add(trailBo);
                            log.info("日期解析失败------------"+e.toString());
                        }
                    }else{
                        mapList.add(trailBo);
                    }
                }else{
                    mapList.add(trailBo);
                }

                if(stateType.equals(GANTRY_CAPTURE) || stateType.equals(STATION_CAPTURE)){
                    map.put(mapKey,trailBo);
                }

            }
        }
        return mapList;
    }


    /**
     * 获取门架抓拍流水
     *
     * @param snapshotFlow
     */
    /** 本次可疑检测过程中抓拍到的车牌颜色（车牌 -> 中文颜色标签），用于拟合轨迹无颜色字段时回填 */
    private final Map<String, String> snapshotPlateColorCache = new java.util.concurrent.ConcurrentHashMap<>();

    @Override
    public void syncSnapshotFlow(OdsRtSzdnSnapshotFlowAddcode snapshotFlow) {
        log.info("门架抓拍流水SQL开始查询----------"+new Date());
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String redisDate = sdf.format(now);
        // ----- 分页范围
        List<OdsRtSzdnSnapshotFlowAddcode> list = snapshotFlowAddcodeService.selectOdsRtSzdnSnapshotFlowAddcodeListNew(snapshotFlow);
        for (OdsRtSzdnSnapshotFlowAddcode bo : list) {
            if (CommonUtil.isNotBlank(bo.getPlatenumber()) && CommonUtil.isNotBlank(bo.getPlatecolor())) {
                snapshotPlateColorCache.put(bo.getPlatenumber(), bo.getPlatecolor());
            }
        }
        log.info("门架抓拍流水SQL结束查询----------"+new Date()+"--数据："+list.size());
        for (OdsRtSzdnSnapshotFlowAddcode snapshotFlowAddcode : list) {
            if (CommonUtil.isNotBlank(snapshotFlowAddcode.getPlatenumber()) && null != snapshotFlowAddcode.getSnapshottime()) {
                List<OdsRtSzdnSnapshotFlowAddcode> keyList = new ArrayList<>();
                // 按照路段和车牌
                String key = CommonUtil.isNull(snapshotFlowAddcode.getSectioncode()) + "@@" + CommonUtil.isNull(snapshotFlowAddcode.getPlatenumber());
                String redisKey = this.snapshotFlowListKey(redisDate, key);
                List<OdsRtSzdnSnapshotFlowAddcode> oldList = redisCache.getCacheObject(redisKey);
                if (null != oldList && oldList.size() > 0) {
                    keyList = oldList;
                }
                keyList.add(snapshotFlowAddcode);
                redisCache.setCacheObject(redisKey, keyList);
            }
        }
    }


    /**
     * 获取门架交易流水
     *
     * @param feeRecords
     */
    @Override
    public void syncFeeRecords(OdsLwzxsfsjFeeRecords01 feeRecords) {
        log.info("门架交易流水SQL开始查询----------"+new Date());
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String redisDate = sdf.format(now);
        // ----- 分页范围
        feeRecords.setOrderByFlag("order");
        List<OdsLwzxsfsjFeeRecords01> list = feeRecords01Service.selectOdsLwzxsfsjFeeRecords01ListNew(feeRecords);
        log.info("门架交易流水SQL开始查询----------" + new Date() + "数据--" + list.size());
        for (OdsLwzxsfsjFeeRecords01 feeRecords01 : list) {
            String vehicleplate = CommonUtil.isNull(feeRecords01.getVehicleplate()); // 车牌号_颜色
            if (vehicleplate.indexOf("_") > -1){
                String[] vehicleplateStr = vehicleplate.split("_");
                String vehicleplateChange = CommonUtil.isNull(vehicleplateStr[0]);
                if (CommonUtil.isNotBlank(vehicleplateChange)){
                    // 按照路段和车牌
                    List<OdsLwzxsfsjFeeRecords01> keyList = new ArrayList<>();
                    String key = CommonUtil.isNull(feeRecords01.getSectioncode()) + "@@" + CommonUtil.isNull(vehicleplateChange);
                    String redisKey = this.feeRecordsListKey(redisDate, key);
                    List<OdsLwzxsfsjFeeRecords01> oldList = redisCache.getCacheObject(redisKey);
                    if (null != oldList && oldList.size() > 0) {
                        keyList = oldList;
                    }
                    keyList.add(feeRecords01);
                    redisCache.setCacheObject(redisKey, keyList);
                }
            };
        }
    }

    /**
     * 门架抓拍流水 和 获取门架交易流水 对比
     */
    @Override
    public void separateSnapshotFlowTimeList() {

        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String redisDate = sdf.format(now);

        int roadSupoerMjnum = 3; // 路段：门架抓拍数量和门架流水数量对比
        String roadSupoeMjnumValue = getConfigString(road_supoer_mjnum); // 比例默认为3
        if (CommonUtil.isNotBlank(roadSupoeMjnumValue)){
            roadSupoerMjnum = Integer.parseInt(roadSupoeMjnumValue);
            log.info("从缓存路段：取得门架抓拍数量------："+roadSupoeMjnumValue);
        }

        long thirtyMinutesInMillis = 60 * 60 * 1000; // 30分钟转换为毫秒

        Collection<String> keys = redisCache.keys(Constants.snapshotFlowList + redisDate + "*");
        if (null != keys && keys.size() > 0) {
            for (String key : keys) {
                List<OdsRtSzdnSnapshotFlowAddcode> keyList = redisCache.getCacheObject(key);
                if (null != keyList && keyList.size() >= roadSupoerMjnum) {
                    // 按照车辆时间排序
                    keyList =  keyList.stream().sorted(Comparator.comparing(OdsRtSzdnSnapshotFlowAddcode::getSnapshottime))
                            .collect(Collectors.toList());

                    // 判断有几次通行
                    List<OdsRtSzdnSnapshotFlowAddcode> snapshotList = new ArrayList<>();
                    for (int i = 0; i < keyList.size(); i++) {
                        OdsRtSzdnSnapshotFlowAddcode rtndata = keyList.get(i);
                        if (i == 0) {
                            snapshotList.add(rtndata);
                        } else {
                            // 时间相差1个小时之内为同一组
                            Date preSnapshottime = keyList.get(i - 1).getSnapshottime();
                            Date snapshottime = rtndata.getSnapshottime();

                            long diff = Math.abs(snapshottime.getTime() - preSnapshottime.getTime());
                            if (diff > thirtyMinutesInMillis) {
                                // 超过了60分钟
                                this.isFeeRecordsExist(key, snapshotList, roadSupoerMjnum,redisDate);

                                // 重新计算---------------
                                snapshotList = new ArrayList<>();
                                snapshotList.add(rtndata);

                            } else {
                                snapshotList.add(rtndata);
                            }
                        }
                    }
                    this.isFeeRecordsExist(key, snapshotList, roadSupoerMjnum,redisDate);
                }
            }
        }

        // 删除redis
        if (null != keys && keys.size() > 0){
            // 删除redis
            redisCache.deleteObject(keys);
        }

        Collection<String> freeKeys = redisCache.keys(Constants.feeRecordsList + redisDate + "*");
        if (null != freeKeys && freeKeys.size() > 0){
            // 删除redis
            redisCache.deleteObject(freeKeys);
        }

        Collection<String> trailFittingKeys = redisCache.keys(Constants.trailFittingList + redisDate + "*");
        if (null != trailFittingKeys && trailFittingKeys.size() > 0){
            // 删除redis
            redisCache.deleteObject(trailFittingKeys);
        }


    }

    /**
     * 对比找到可疑车辆
     * @param key
     * @param snapshotList
     * @param roadSupoerMjnum
     */
    private void isFeeRecordsExist(String key, List<OdsRtSzdnSnapshotFlowAddcode> snapshotList, int roadSupoerMjnum, String redisDate) {

        if (CommonUtil.isBlank(key) || null == snapshotList || snapshotList.size() < roadSupoerMjnum || snapshotList.size() < 2) {
            return;
        }
        String[] roadCarKeyStr = key.split(":");
        if (roadCarKeyStr.length <= 1) {
            return;
        }

        // 门架字典：优先按主数据 gantryCode 解析中文门架名
        List<OdsSzdnGantry> gantryList = odsSzdnGantryService.getGantryRedis();
        Map<String, OdsSzdnGantry> gantryMao = new HashMap<>();
        for (OdsSzdnGantry rtnOdsSzdnGantry : gantryList) {
            gantryMao.put(CommonUtil.isNull(rtnOdsSzdnGantry.getGantryCode()), rtnOdsSzdnGantry);
        }

        Map<String, OdsSzdnSection> sectionMap = sectionService.getSectionMap();
        String stateType = GANTRY_CAPTURE;
        SimpleDateFormat format2 = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");

        OdsRtSzdnSnapshotFlowAddcode firstBo = snapshotList.get(0);
        OdsRtSzdnSnapshotFlowAddcode endBo = snapshotList.get(snapshotList.size() - 1);
        Date startTime = firstBo.getSnapshottime();
        Date endTime = endBo.getSnapshottime();
        if (null == startTime || null == endTime) {
            return;
        }
        long startTimeLong = startTime.getTime();
        long endTimeLong = endTime.getTime();

        String roadCarKey = roadCarKeyStr[1];
        String sectionCode = CommonUtil.isNull(firstBo.getSectioncode());
        String sectionName = resolveSectionName(sectionCode, firstBo.getSectionname(), sectionMap);
        String roadCode = "";
        if (sectionMap.containsKey(sectionCode)) {
            roadCode = CommonUtil.isNull(sectionMap.get(sectionCode).getRoadCode());
        }

        String redisKey = this.feeRecordsListKey(redisDate, roadCarKey);
        List<OdsLwzxsfsjFeeRecords01> oldList = redisCache.getCacheObject(redisKey);
        int freeCountNum = 0; // 计费模块响应计费成功次数
        Integer axleMin = null;
        Integer axleMax = null;
        if (null != oldList && oldList.size() > 0) {
            for (OdsLwzxsfsjFeeRecords01 feeRecords01 : oldList) {
                Date transtime = feeRecords01.getTranstime();
                if (null == transtime) {
                    continue;
                }
                long transtimelong = transtime.getTime();
                if (transtimelong < startTimeLong || transtimelong > endTimeLong) {
                    continue;
                }
                BigDecimal fee = feeRecords01.getFee();
                if (null != fee && fee.compareTo(BigDecimal.ZERO) > 0) {
                    freeCountNum = freeCountNum + 1;
                }
                if (null != feeRecords01.getAxlecount() && feeRecords01.getAxlecount() > 0) {
                    int ax = feeRecords01.getAxlecount().intValue();
                    axleMin = (null == axleMin || ax < axleMin) ? ax : axleMin;
                    axleMax = (null == axleMax || ax > axleMax) ? ax : axleMax;
                }
            }
        }

        // 按抓拍与交易对比结果识别可疑场景：全程屏蔽 / 入口少轴(含部分屏蔽组合) / 部分屏蔽
        String escapedType = null;
        String escapedTfcj = null;
        String passType = null;
        String escapedTypeRemark = null;
        if (freeCountNum == 0) {
            escapedType = Constants.escapedType_20;
            escapedTfcj = "3";  // 路段屏蔽
            passType = "无通行介质";
            escapedTypeRemark = sectionName + "路段全程屏蔽：其中门架牌识流水数量:" + snapshotList.size() + "，门架交易成功流水数量:0。";
        } else if (null != axleMax && null != axleMin && axleMax > axleMin) {
            boolean partialShield = freeCountNum < snapshotList.size();
            escapedType = partialShield ? (Constants.escapedType_20 + ",10") : "10";
            escapedTfcj = partialShield ? "2" : "3";
            passType = "OBU";
            String sceneName = partialShield ? "部分屏蔽并入口少轴" : "入口少轴";
            escapedTypeRemark = sectionName + "路段" + sceneName + "：其中门架牌识流水数量:" + snapshotList.size()
                    + "，门架交易成功流水数量:" + freeCountNum + "，申报最大轴数:" + axleMax + "，最小轴数:" + axleMin + "。";
        } else if (freeCountNum < snapshotList.size() && (snapshotList.size() - freeCountNum) >= 2) {
            escapedType = Constants.escapedType_20;
            escapedTfcj = "2";
            passType = "CPC卡";
            escapedTypeRemark = sectionName + "路段部分屏蔽：其中门架牌识流水数量:" + snapshotList.size() + "，门架交易成功流水数量:" + freeCountNum + "。";
        }

        if (null == escapedType) {
            return;
        }

        String carNo = firstBo.getPlatenumber();
        // 说明：抓拍分组本身就会产生拟合轨迹（zdata_trail_fitting），不能用拟合轨迹时间范围否决门架交易屏蔽判定，
        // 是否逃费以本分组时间窗口内「牌识流水 vs 成功交易流水/轴数」对比结果为准。

        String platecolor = CommonUtil.isNotBlank(firstBo.getPlatecolor()) ? firstBo.getPlatecolor() : "蓝色";
        String segmentId = carNo + "_" + sectionCode + "_" + startTimeLong;

        ZdataTrailTracks tracks = new ZdataTrailTracks();
        tracks.setUuid(segmentId);
        tracks.setPlateKey(carNo);
        tracks.setEnterTime(startTime);

        String startGantryid = CommonUtil.isNull(firstBo.getGantrycode());
        tracks.setEntollstationid(startGantryid);
        tracks.setEntollstationname(resolveGantryDisplayName(startGantryid, gantryMao.get(startGantryid), firstBo.getGantryname()));
        if (gantryMao.containsKey(startGantryid)) {
            OdsSzdnGantry odsSzdnGantry = gantryMao.get(startGantryid);
            if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                tracks.setStartLon(odsSzdnGantry.getLon());
            }
            if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                tracks.setStratLat(odsSzdnGantry.getLat());
            }
        }

        tracks.setExitTime(endTime);
        String endGantryid = CommonUtil.isNull(endBo.getGantrycode());
        tracks.setExtollstationid(endGantryid);
        tracks.setExtollstationname(resolveGantryDisplayName(endGantryid, gantryMao.get(endGantryid), endBo.getGantryname()));
        if (gantryMao.containsKey(endGantryid)) {
            OdsSzdnGantry odsSzdnGantry = gantryMao.get(endGantryid);
            if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                tracks.setEndLon(odsSzdnGantry.getLon());
            }
            if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                tracks.setEndLat(odsSzdnGantry.getLat());
            }
        }

        tracks.setEnvehicleid(carNo);
        tracks.setExvehicleid(carNo);

        int axleCount = (null != axleMax && axleMax > 0)
                ? axleMax
                : defaultAxleCountForCartype(CommonUtil.isNull(firstBo.getCartypecode()), firstBo.getCartype());
        tracks.setEnaxlecount(axleCount);
        tracks.setCarNum((long) axleCount);
        tracks.setPassType(passType);
        tracks.setEnvehicletype(resolveCarTypeDictCode(CommonUtil.isNull(firstBo.getCartypecode()), firstBo.getCartype(), axleCount));

        if (CommonUtil.isNotBlank(tracks.getStartLon())) {
            tracks.setStartLonDec(new BigDecimal(tracks.getStartLon()));
        }
        if (CommonUtil.isNotBlank(tracks.getStratLat())) {
            tracks.setStratLatDec(new BigDecimal(tracks.getStratLat()));
        }
        if (CommonUtil.isNotBlank(tracks.getEndLon())) {
            tracks.setEndLonDec(new BigDecimal(tracks.getEndLon()));
        }
        if (CommonUtil.isNotBlank(tracks.getEndLat())) {
            tracks.setEndLatDec(new BigDecimal(tracks.getEndLat()));
        }

        // 车辆轨迹点：设备名称一律解析为中文门架名，路段编码/路线编码按各自抓拍点填充
        List<TrailBo> josnList = new ArrayList<>();
        for (OdsRtSzdnSnapshotFlowAddcode snapshotBo : snapshotList) {
            TrailBo trailBo = new TrailBo();
            String gantryCode = CommonUtil.isNull(snapshotBo.getGantrycode());
            String pointSectionCode = CommonUtil.isNull(snapshotBo.getSectioncode());

            trailBo.setStateType(stateType);
            trailBo.setPlatenumber(snapshotBo.getPlatenumber());
            trailBo.setLocationId(gantryCode);
            trailBo.setLocationCode(gantryCode);
            trailBo.setPointUuid(snapshotBo.getDatauuid());
            trailBo.setSectionCode(pointSectionCode);

            Date captureTime = snapshotBo.getSnapshottime();
            if (null != captureTime) {
                trailBo.setCaptureTime(format2.format(captureTime));
            }

            trailBo.setDevCode(gantryCode);
            trailBo.setDevName(resolveGantryDisplayName(gantryCode, gantryMao.get(gantryCode), snapshotBo.getGantryname()));
            if (gantryMao.containsKey(gantryCode)) {
                OdsSzdnGantry odsSzdnGantry = gantryMao.get(gantryCode);
                trailBo.setPileno(odsSzdnGantry.getPileNo());
                if (CommonUtil.isNotBlank(odsSzdnGantry.getLon())) {
                    trailBo.setLon(new BigDecimal(odsSzdnGantry.getLon()));
                }
                if (CommonUtil.isNotBlank(odsSzdnGantry.getLat())) {
                    trailBo.setLat(new BigDecimal(odsSzdnGantry.getLat()));
                }
            }

            String pointRoadCode = roadCode;
            if (sectionMap.containsKey(pointSectionCode)) {
                pointRoadCode = CommonUtil.isNull(sectionMap.get(pointSectionCode).getRoadCode());
            }
            trailBo.setRoadCode(pointRoadCode);
            josnList.add(trailBo);
        }

        tracks.setEscapedType(escapedType);
        tracks.setEscapedTypeRemark(escapedTypeRemark);
        tracks.setEscapedTfcj(escapedTfcj);
        tracks.setPlateColor(platecolor);

        TrailInfo trailInfo = new TrailInfo();
        trailInfo.setTracks(tracks);
        trailInfo.setTrailList(josnList);
        trailInfo.setTrailUuid(segmentId);

        // 判断门架抓拍是否经过了虚拟门架；Redis key 按路段+起始时间区分，避免同车多段互相覆盖
        if (this.getIsVirtualFlag(trailInfo.getTrailList())) {
            String kykey = this.getSuspiciousKey(redisDate, segmentId);
            redisCache.setCacheObject(kykey, trailInfo);
        }
    }

    /**
     * 解析路段中文简称（去掉末尾“路段”便于统一拼接“XX路段...”备注）
     */
    private String resolveSectionName(String sectionCode, String snapshotSectionName, Map<String, OdsSzdnSection> sectionMap) {
        String name = "";
        if (CommonUtil.isNotBlank(sectionCode) && sectionMap.containsKey(sectionCode)) {
            name = CommonUtil.isNull(sectionMap.get(sectionCode).getSectionName());
        }
        if (CommonUtil.isBlank(name)) {
            name = CommonUtil.isNull(snapshotSectionName);
        }
        if (CommonUtil.isBlank(name)) {
            name = CommonUtil.isNull(sectionCode);
        }
        if (name.endsWith("路段") && name.length() > 2) {
            name = name.substring(0, name.length() - 2);
        }
        return name;
    }

    /**
     * 统计轨迹点中出现次数最多的路段中文名
     */
    private String resolveDominantSectionName(List<TrailBo> josnList, Map<String, OdsSzdnSection> sectionMap, String defaultName) {
        Map<String, Integer> countMap = new HashMap<>();
        if (null != josnList) {
            for (TrailBo bo : josnList) {
                String sc = CommonUtil.isNull(bo.getSectionCode());
                if (CommonUtil.isNotBlank(sc)) {
                    countMap.put(sc, countMap.containsKey(sc) ? countMap.get(sc) + 1 : 1);
                }
            }
        }
        String bestCode = "";
        int bestCount = 0;
        for (Map.Entry<String, Integer> entry : countMap.entrySet()) {
            if (entry.getValue() > bestCount) {
                bestCount = entry.getValue();
                bestCode = entry.getKey();
            }
        }
        return resolveSectionName(bestCode, defaultName, sectionMap);
    }

    /**
     * 门架名称解析：主数据名称 > 抓拍流水自带 gantryname > 门架编码兜底
     */
    private String resolveGantryDisplayName(String gantryCode, OdsSzdnGantry gantry, String snapshotGantryName) {
        if (null != gantry && CommonUtil.isNotBlank(gantry.getGantryName())) {
            return gantry.getGantryName();
        }
        if (CommonUtil.isNotBlank(snapshotGantryName) && !snapshotGantryName.equals(gantryCode)) {
            return snapshotGantryName;
        }
        return gantryCode;
    }

    /**
     * 将抓拍 cartypecode/cartype 归一化为 car_type 字典值（客 1-4、货 11-16、专项 21-26）
     */
    private String resolveCarTypeDictCode(String cartypecode, String cartype, int axleCount) {
        String code = CommonUtil.isNull(cartypecode).trim();
        String name = CommonUtil.isNull(cartype).trim();

        if (name.contains("专项")) {
            return (code.matches("2[1-6]")) ? code : "21";
        }
        if (name.contains("货车") || name.contains("载货")) {
            if (code.matches("1[1-6]")) {
                return code;
            }
            return truckCarTypeByAxle(axleCount);
        }
        if (name.contains("大型客车") || "20".equals(code)) {
            return axleCount >= 4 ? "4" : "3";
        }
        if (name.contains("越野")) {
            return "2";
        }
        if (name.contains("轿车") || "9".equals(code)) {
            return "1";
        }

        // 无 cartype 文本时按编码白名单或常见原始码转换
        if (code.matches("[1-4]|1[1-6]|2[1-6]")) {
            return code;
        }
        if ("30".equals(code)) {
            return "11";
        }
        if ("31".equals(code)) {
            return truckCarTypeByAxle(axleCount);
        }
        return "1";
    }

    private String truckCarTypeByAxle(int axleCount) {
        if (axleCount <= 2) {
            return "11";
        }
        if (axleCount == 3) {
            return "12";
        }
        if (axleCount == 4) {
            return "13";
        }
        if (axleCount == 5) {
            return "14";
        }
        return "16";
    }

    private int defaultAxleCountForCartype(String cartypecode, String cartype) {
        String code = resolveCarTypeDictCode(cartypecode, cartype, 2);
        switch (code) {
            case "3":
                return 3;
            case "4":
            case "13":
            case "14":
            case "24":
            case "25":
            case "26":
                return 4;
            case "12":
            case "22":
            case "23":
                return 3;
            case "15":
                return 5;
            case "16":
                return 6;
            default:
                return 2;
        }
    }

    /**
     * 补充跨省/路段屏蔽分支的车辆基础字段（车种车型、轴数、通行标识）
     */
    private void fillSuspiciousBaseFields(ZdataTrailTracks tracks, List<TrailBo> josnList,
                                          Map<String, OdsSzdnSection> sectionMap, String defaultPassType) {
        if (null == tracks) {
            return;
        }
        int axHint = tracks.getEnaxlecount() == null ? 2 : tracks.getEnaxlecount();
        String rawVt = CommonUtil.isNull(tracks.getEnvehicletype()).trim();
        if ("9".equals(rawVt)) {
            tracks.setEnvehicletype("1");
        } else if ("11".equals(rawVt)) {
            // zdata_trail_fitting.envehicletype 来自抓拍 cartypecode：11 为越野车（客车）
            tracks.setEnvehicletype("2");
        } else if ("20".equals(rawVt)) {
            tracks.setEnvehicletype(axHint >= 4 ? "4" : "3");
        } else if ("30".equals(rawVt)) {
            tracks.setEnvehicletype("11");
        } else if ("31".equals(rawVt)) {
            tracks.setEnvehicletype(truckCarTypeByAxle(axHint > 0 ? axHint : 4));
        } else if (!rawVt.matches("[1-4]|1[1-6]|2[1-6]")) {
            tracks.setEnvehicletype(resolveCarTypeDictCode(rawVt, null, axHint > 0 ? axHint : 2));
        }
        if (CommonUtil.isBlank(tracks.getPlateColor())) {
            String cachedColor = snapshotPlateColorCache.get(tracks.getPlateKey());
            if (CommonUtil.isNotBlank(cachedColor)) {
                tracks.setPlateColor(cachedColor);
            }
        }
        if (null == tracks.getEnaxlecount()) {
            tracks.setEnaxlecount(defaultAxleCountForCartype(tracks.getEnvehicletype(), null));
        }
        if (null == tracks.getCarNum()) {
            tracks.setCarNum(Long.valueOf(tracks.getEnaxlecount()));
        }
        if (CommonUtil.isBlank(tracks.getPassType())) {
            tracks.setPassType(CommonUtil.isNotBlank(defaultPassType) ? defaultPassType : "无通行介质");
        }
        // 同步将轨迹点内未解析的中文门架名补齐，避免 devName 为空
        if (null != josnList) {
            List<OdsSzdnGantry> gantryList = odsSzdnGantryService.getGantryRedis();
            Map<String, OdsSzdnGantry> gantryMao = new HashMap<>();
            for (OdsSzdnGantry g : gantryList) {
                gantryMao.put(CommonUtil.isNull(g.getGantryCode()), g);
            }
            for (TrailBo bo : josnList) {
                String code = CommonUtil.isNotBlank(bo.getDevCode()) ? bo.getDevCode() : bo.getLocationCode();
                if (CommonUtil.isBlank(bo.getDevName()) || bo.getDevName().equals(code)) {
                    bo.setDevName(resolveGantryDisplayName(code, gantryMao.get(code), null));
                }
            }
        }
    }


    /**
     * 根据 流水节点 ---和 获取门架交易流水 对比
     */
    private void separateUnfiitingList(List<ZdataTrailTracks> carlistRtn, Map<String,OdsLwzxsfsjFeeRecords01> feeRecords01Map) {
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String redisDate = sdf.format(now);
        BigDecimal bite = new BigDecimal("0.5");  // 门架抓拍和流水抓拍占比

        log.info("生成可疑的数据开始："+new Date());
        log.info("参数:轨迹点数量" + carlistRtn.size());

        if (null != carlistRtn && carlistRtn.size() > 0 && null !=feeRecords01Map) {
            for (ZdataTrailTracks tracks : carlistRtn) {
                if (null != tracks) {
                    String carNo = CommonUtil.isNull(tracks.getPlateKey());
                    String keyValue = tracks.getTrailPoints(); // 行驶轨迹
                    String typeFlag = CommonUtil.isNull(tracks.getFlag());
                    List<TrailBo> josnList = new ArrayList<TrailBo>();
                    if (CommonUtil.isNotBlank(keyValue)) {
                        josnList = JSON.parseArray(keyValue, TrailBo.class);
                        if (null != josnList && josnList.size() > 0){
                            // 没有轨迹点的s
                            if (typeFlag.equals("0")) {
                                tracks.setFlag("currentTrack"); // 设置起点和终点
                            }

                            // ---------------------------分析场景: 路段抓拍和流水抓拍 占比
                            int conutGantryCapture = 0; // 门架抓拍流水
                            int conutFeeRecord = 0; // 门架抓拍流水
                            int sussFeeRecord = 0; // 成功门架抓拍流水

                            for (TrailBo rtnTrailBo : josnList) {
                                String stateType = CommonUtil.isNull(rtnTrailBo.getStateType());
                                String pointUuid = CommonUtil.isNull(rtnTrailBo.getPointUuid());
                                if (stateType.equals(GANTRY_CAPTURE)) {
                                    // 门架抓拍
                                    conutGantryCapture++;
                                }else if (stateType.equals(FeeRecord)) {
                                    // 卡口流水
                                    conutFeeRecord++;
                                    if (CommonUtil.isNotBlank(pointUuid)){
                                        Object feeRecordObj = feeRecords01Map.get(pointUuid);
                                        if (null != feeRecordObj) {
                                            OdsLwzxsfsjFeeRecords01 rtnFeeRecords01 = (OdsLwzxsfsjFeeRecords01) feeRecordObj;
                                            BigDecimal fee = rtnFeeRecords01.getFee();
                                            if (null != fee && fee.compareTo(BigDecimal.ZERO) > 0) {
                                                sussFeeRecord ++;
                                            }
                                        }
                                    }
                                }
                            }

                            boolean addFlag = false;
                            String escapedTfcj = "";  // 逃费场景
                            String escapedTypeRemark = ""; // 场景描述
                            String escapedType = "";
                            if (conutFeeRecord == 0){
                                // 全屏蔽
                                escapedTypeRemark = "全程屏蔽：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord+"。";
                                escapedTfcj = "1";
                                escapedType = Constants.escapedType_20;
                                addFlag = true;
                            }else{
                                if (sussFeeRecord == 0){
                                    escapedTypeRemark = "全程屏蔽(交易成功)：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord+"，"+ "，门架交易流水成功数量:" + sussFeeRecord+"。";
                                    escapedTfcj = "3";
                                    escapedType = Constants.escapedType_20;
                                    addFlag = true;
                                } else{
                                    BigDecimal costBite = new BigDecimal(conutFeeRecord).divide(new BigDecimal(sussFeeRecord), 4, BigDecimal.ROUND_HALF_UP);
                                    if (bite.compareTo(costBite) >= 0){
                                        escapedTypeRemark = "部分屏蔽(交易成功)：其中门架牌识流水数量:" + conutGantryCapture + "，门架交易流水数量:" + conutFeeRecord+"，"+ "，门架交易流水成功数量:" + sussFeeRecord+"。";
                                        escapedTfcj = "2";
                                        escapedType = Constants.escapedType_20;
                                        addFlag = true;
                                    }
                                }
                            }

                            if (addFlag) {
                                tracks.setEscapedTfcj(escapedTfcj);  // 逃费场景
                                tracks.setEscapedType(escapedType); //
                                tracks.setEscapedTypeRemark(escapedTypeRemark);

                                TrailInfo trailInfo = this.changeData(tracks, josnList); // 获取设备的经纬度

                                // 车牌颜色
                                tracks.setPlateColor(this.getPlateColor(trailInfo.getTrailList()));
                                trailInfo.setTrailUuid(carNo);

                                String suspiciousKey = this.getSuspiciousKey(redisDate, carNo);
                                redisCache.setCacheObject(suspiciousKey, trailInfo);
                            }

                        }
                    }
                }

            }
        }
        log.info("生成可疑车辆的数据结束："+new Date());

    }

    /**
     * 数据推送
     */
    @Override
    public void syncSuspiciousCarDB() {
        // 从redis拿
        List<TrailInfo> trailInfoList = new ArrayList<>();
        Date now = new Date();
        SimpleDateFormat sdf = new SimpleDateFormat("yyyyMMdd");
        String formattedDate = sdf.format(now);

        Collection<String> keys = redisCache.keys(Constants.car_uspicious + formattedDate + "*");
        if (null != keys && keys.size() > 0){
            for (String key : keys) {
                TrailInfo trailInfo = redisCache.getCacheObject(key);
                trailInfoList.add(trailInfo);
            }
        }

        SuspiciousCarVO suspiciousCarVO;
        try {
            suspiciousCarVO = SuspiciousSyncRequestFactory.create(
                    trailInfoList,
                    suspiciousSyncSecret,
                    System.currentTimeMillis(),
                    UUID.randomUUID().toString());
        } catch (Exception e) {
            throw new IllegalStateException("Unable to authenticate suspicious-car synchronization request", e);
        }
        log.info("调用接口开始--------："+new Date());
        JSONObject jsonObject = sysBaseClient.syncSuspiciousCarTask(suspiciousCarVO);
        Integer responseCode = jsonObject.getInteger(AjaxResult.CODE_TAG);
        log.info("调用接口结束--------："+new Date());
        log.info(jsonObject.toJSONString());
        if (responseCode == HttpStatus.SUCCESS) {
            log.info("调用接口成功返回--------："+new Date());
            if (null != keys && keys.size() > 0){
                // 删除redis
                redisCache.deleteObject(keys);
            }
        }

    }
}
