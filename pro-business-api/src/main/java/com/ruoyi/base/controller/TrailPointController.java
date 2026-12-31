package com.ruoyi.base.controller;

import com.ruoyi.base.domain.TrailBo;
import com.ruoyi.base.service.IOdsCxztFwqcllsService;
import com.ruoyi.base.service.IOdsLwzxsfsjFeeRecords01Service;
import com.ruoyi.base.service.IOdsLwzxsfsjFeeStationEnter01Service;
import com.ruoyi.base.service.IOdsLwzxsfsjFeeStationExit01Service;
import com.ruoyi.base.service.IOdsRtSzdnSnapshotFlowAddcodeService;
import com.ruoyi.base.service.IOdsRtSzdnSnapshotFlowProvcaptureAddcodeService;
import com.ruoyi.base.service.IOdsRtSzdnSnapshotFlowStationcaptureAddcodeService;
import com.ruoyi.base.service.IOdsSzdnProvinceBorderVehicleWeightNewstructureService;
import com.ruoyi.base.service.ISysUtilService;
import com.ruoyi.common.core.controller.BaseController;
import com.ruoyi.common.core.domain.AjaxResult;
import com.ruoyi.common.utils.CommonUtil;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * 轨迹点回查接口（67/68 号设计 P3）。
 *
 * <p>pointUuid 即来源流水的业务键：收费三表=cid（32 位 hex 或带横线 uuid 均可），抓拍五表=datauuid（UUIDv7）。
 * 给定 pointUuid + stateType 反查原始流水，回填设备编号/图片/车牌颜色等轨迹点展示字段。
 * 未传 stateType 时按 8 类来源依次尝试，真实命中后才返回对象；未命中返回 data=null（不返回空壳假命中）。</p>
 */
@RestController
@RequestMapping("/trail")
public class TrailPointController extends BaseController {

    /** getByTrailBo 认识的 8 个规范 stateType（注意称重为 BorderWeighingCapture 而非 BorderWeighing）。 */
    private static final String[] CANONICAL_TYPES = {
            "FeeRecord", "FeeStationEnter", "FeeStationExit",
            "GantryCapture", "StationCapture", "ProvCapture",
            "BorderWeighingCapture", "ServiceAreaCapture"
    };

    @Autowired
    private ISysUtilService sysUtilService;
    @Autowired
    private IOdsSzdnProvinceBorderVehicleWeightNewstructureService provinceBorderVehicleWeightNewstructureService;
    @Autowired
    private IOdsRtSzdnSnapshotFlowAddcodeService snapshotFlowAddcodeService;
    @Autowired
    private IOdsRtSzdnSnapshotFlowProvcaptureAddcodeService provcaptureAddcodeService;
    @Autowired
    private IOdsRtSzdnSnapshotFlowStationcaptureAddcodeService stationcaptureAddcodeService;
    @Autowired
    private IOdsCxztFwqcllsService fwqcllsService;
    @Autowired
    private IOdsLwzxsfsjFeeRecords01Service feeRecords01Service;
    @Autowired
    private IOdsLwzxsfsjFeeStationEnter01Service feeStationEnter01Service;
    @Autowired
    private IOdsLwzxsfsjFeeStationExit01Service feeStationExit01Service;

    @GetMapping("/point/{pointUuid}")
    public AjaxResult getPoint(@PathVariable("pointUuid") String pointUuid,
                               @RequestParam(value = "stateType", required = false) String stateType) {
        if (CommonUtil.isBlank(pointUuid)) {
            return AjaxResult.error("pointUuid 不能为空");
        }
        String pu = pointUuid.trim();
        String canonical = null;
        if (stateType != null && !stateType.trim().isEmpty()) {
            canonical = normalizeStateType(stateType);
            if (canonical == null) {
                return AjaxResult.error("不支持的 stateType: " + stateType);
            }
        }
        String[] candidates = canonical != null ? new String[]{canonical} : CANONICAL_TYPES;
        for (String type : candidates) {
            if (existsInSource(type, pu)) {
                TrailBo query = new TrailBo();
                query.setPointUuid(pu);
                query.setStateType(type);
                TrailBo filled = sysUtilService.getByTrailBo(query);
                if (filled != null) {
                    filled.setStateType(type);
                }
                return AjaxResult.success(filled);
            }
        }
        // 明确未命中：data=null，调用方可据此判定而非把空壳当成功
        return AjaxResult.success(null);
    }

    /** 兼容 ZdTrails: 前缀、BorderWeighing 短别名与大小写，统一成 getByTrailBo 规范值。 */
    private String normalizeStateType(String raw) {
        String st = raw.trim();
        if (st.startsWith("ZdTrails:")) {
            st = st.substring("ZdTrails:".length());
        }
        if ("borderweighing".equalsIgnoreCase(st)) {
            return "BorderWeighingCapture";
        }
        for (String type : CANONICAL_TYPES) {
            if (type.equalsIgnoreCase(st)) {
                return type;
            }
        }
        return null;
    }

    /** 直接查底层来源 Map（key 即入参 pointUuid），避免 getByTrailBo 对入口/出口写 imagesArry="" 无法区分命中与未命中。 */
    private boolean existsInSource(String type, String pointUuid) {
        switch (type) {
            case "BorderWeighingCapture":
                return hasKey(provinceBorderVehicleWeightNewstructureService
                        .selectOdsSzdnProvinceBorderVehicleWeightNewstructureByQueryUuids(pointUuid), pointUuid);
            case "GantryCapture":
                return hasKey(snapshotFlowAddcodeService
                        .selectOdsRtSzdnSnapshotFlowAddcodeByQueryUuids(pointUuid, "", ""), pointUuid);
            case "ProvCapture":
                return hasKey(provcaptureAddcodeService
                        .selectOdsRtSzdnSnapshotFlowProvcaptureAddcodeByQueryUuids(pointUuid), pointUuid);
            case "ServiceAreaCapture":
                return hasKey(fwqcllsService
                        .selectOdsCxztFwqcllsByQueryUuids(pointUuid), pointUuid);
            case "StationCapture":
                return hasKey(stationcaptureAddcodeService
                        .selectOdsRtSzdnSnapshotFlowStationcaptureAddcodeByQueryUuids(pointUuid, "", ""), pointUuid);
            case "FeeRecord":
                return hasKey(feeRecords01Service
                        .selectOdsLwzxsfsjFeeRecords01ByQueryUuids(pointUuid, "", ""), pointUuid);
            case "FeeStationEnter":
                return hasKey(feeStationEnter01Service
                        .selectOdsLwzxsfsjFeeStationEnter01ByQueryUuids(pointUuid), pointUuid);
            case "FeeStationExit":
                return hasKey(feeStationExit01Service
                        .selectOdsLwzxsfsjFeeStationExit01ByQueryUuids(pointUuid), pointUuid);
            default:
                return false;
        }
    }

    private boolean hasKey(Map<String, ?> map, String key) {
        return map != null && map.containsKey(key);
    }
}
