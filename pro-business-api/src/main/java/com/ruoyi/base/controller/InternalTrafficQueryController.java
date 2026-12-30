package com.ruoyi.base.controller;

import com.ruoyi.base.domain.CarParaVO;
import com.ruoyi.base.domain.DwdLcztFwqjcxx;
import com.ruoyi.base.domain.DwdLcztSfsjcxx;
import com.ruoyi.base.domain.DwdLcztSfzjcxx;
import com.ruoyi.base.domain.OdsCxztFwqclls;
import com.ruoyi.base.domain.OdsLwzxsfsjFeeGantryFusion01;
import com.ruoyi.base.domain.OdsLwzxsfsjFeeRecords01;
import com.ruoyi.base.domain.OdsLwzxsfsjFeeStationEnter01;
import com.ruoyi.base.domain.OdsLwzxsfsjFeeStationExit01;
import com.ruoyi.base.domain.OdsRtSzdnSnapshotFlowAddcode;
import com.ruoyi.base.domain.OdsRtSzdnSnapshotFlowProvcaptureAddcode;
import com.ruoyi.base.domain.OdsRtSzdnSnapshotFlowStationcaptureAddcode;
import com.ruoyi.base.domain.OdsSzdnGantry;
import com.ruoyi.base.domain.OdsSzdnProvinceBorderVehicleWeightNewstructure;
import com.ruoyi.base.domain.OdsSzdnSection;
import com.ruoyi.base.domain.OdsSzdnToll;
import com.ruoyi.base.domain.OdsYhglVBaseOrg;
import com.ruoyi.base.domain.TrailBo;
import com.ruoyi.base.domain.ZdataTrailFitting;
import com.ruoyi.base.mapper.ZdataTrailFittingMapper;
import com.ruoyi.common.core.controller.BaseController;
import com.ruoyi.common.core.domain.AjaxResult;
import com.ruoyi.common.core.page.TableDataInfo;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

/**
 * 机器身份（backend → api）只读查询门面，统一前缀 {@code /api/v1/internal}。
 *
 * <p>背景：ADR-009 后 {@code /base/**} 只接受 Portal RS256 用户 JWT，明确禁止
 * {@code X-Internal-Token} 冒充用户身份；但 backend 原有的 RestTemplate 与 Forest 客户端
 * 携带的是服务间令牌。本门面只做<b>只读查询</b>的显式转发（直接调用既有 Controller 方法，
 * 不改响应契约、不走 servlet FORWARD 二次分发），由
 * {@link com.ruoyi.base.config.InternalEndpointGuardConfig} 校验 {@code X-Internal-Token}。</p>
 *
 * <p>安全边界：只暴露 backend 实际调用的 GET 查询/只读导出端点，不暴露 saveRedis、
 * syncTrack、syncSuspiciousCar 等写入/同步动作；{@code /base/**} 的用户 JWT 语义完全不变。</p>
 */
@RestController
@RequestMapping("/api/v1/internal")
public class InternalTrafficQueryController extends BaseController {

    @Autowired
    private ZdataTrailFittingMapper zdataTrailFittingMapper;
    @Autowired
    private OdsRtSzdnSnapshotFlowAddcodeController snapshotController;
    @Autowired
    private OdsLwzxsfsjFeeRecords01Controller feeRecordsController;
    @Autowired
    private SysUtilController sysUtilController;
    @Autowired
    private OdsRtSzdnSnapshotFlowProvcaptureAddcodeController provcaptureController;
    @Autowired
    private OdsRtSzdnSnapshotFlowStationcaptureAddcodeController stationcaptureController;
    @Autowired
    private OdsSzdnProvinceBorderVehicleWeightNewstructureController vehicleWeightController;
    @Autowired
    private OdsLwzxsfsjFeeGantryFusion01Controller feeGantryController;
    @Autowired
    private OdsLwzxsfsjFeeStationEnter01Controller feeStationEnterController;
    @Autowired
    private OdsLwzxsfsjFeeStationExit01Controller feeStationExitController;
    @Autowired
    private OdsCxztFwqcllsController fwqcllsController;
    @Autowired
    private OdsYhglVBaseOrgController orgController;
    @Autowired
    private OdsSzdnSectionController sectionController;
    @Autowired
    private OdsSzdnGantryController gantryController;
    @Autowired
    private DwdLcztFwqjcxxController fwqjcxxController;
    @Autowired
    private DwdLcztSfsjcxxController sfsjcxxController;
    @Autowired
    private DwdLcztSfzjcxxController sfzjcxxController;
    @Autowired
    private OdsSzdnTollController tollController;

    // ---------------- 门架抓拍 ----------------

    @GetMapping("/base/snapshotflow/list")
    public TableDataInfo snapshotList(OdsRtSzdnSnapshotFlowAddcode query) {
        return snapshotController.list(query);
    }

    @GetMapping("/base/snapshotflow/listToExport")
    public List<OdsRtSzdnSnapshotFlowAddcode> snapshotExport(OdsRtSzdnSnapshotFlowAddcode query) {
        return snapshotController.listToExport(query);
    }

    @GetMapping("/base/snapshotflow/earliest-time")
    public Long snapshotEarliestTime() {
        return snapshotController.getEarliestSnapshottime();
    }

    @GetMapping("/base/snapshotflow/{bigId}")
    public OdsRtSzdnSnapshotFlowAddcode snapshotDetail(@PathVariable("bigId") String bigId) {
        return snapshotController.getInfo(bigId);
    }

    // ---------------- 收费流水 ----------------

    @GetMapping("/base/feerecords/list")
    public TableDataInfo feeList(OdsLwzxsfsjFeeRecords01 query) {
        return feeRecordsController.list(query, null, null);
    }

    @GetMapping("/base/feerecords/listToExport")
    public List<OdsLwzxsfsjFeeRecords01> feeExport(OdsLwzxsfsjFeeRecords01 query) {
        return feeRecordsController.listToExport(query, null, null);
    }

    @GetMapping("/base/feerecords/{bigId}")
    public OdsLwzxsfsjFeeRecords01 feeDetail(@PathVariable("bigId") String bigId) {
        return feeRecordsController.getInfo(bigId);
    }

    // ---------------- 拟合轨迹（直连 opt2 Mapper，不依赖 ES） ----------------

    @GetMapping("/base/fitting/list")
    public TableDataInfo fittingList(ZdataTrailFitting query) {
        startPage();
        List<ZdataTrailFitting> list = zdataTrailFittingMapper.selectZdataTrailFittingList(query);
        return getDataTable(list);
    }

    @GetMapping("/base/fitting/{cid}")
    public AjaxResult fittingDetail(@PathVariable("cid") String cid) {
        return AjaxResult.success(zdataTrailFittingMapper.selectZdataTrailFittingById(cid));
    }

    // ---------------- 轨迹查询 ----------------

    @GetMapping("/base/sysutil/carTrackQueryByCarNo")
    public TableDataInfo carTrackByCarNo(CarParaVO query) {
        return sysUtilController.carTrackQueryByCarNo(query);
    }

    @GetMapping("/base/sysutil/carTrackQueryByTime")
    public TableDataInfo carTrackByTime(CarParaVO query) {
        return sysUtilController.carTrackQueryByTime(query);
    }

    @GetMapping("/base/sysutil/getByTrailBo")
    public TrailBo getByTrailBo(TrailBo query) {
        return sysUtilController.getByTrailBo(query);
    }

    // ---------------- 扩展流水 ----------------

    @GetMapping("/base/provcapture/list")
    public TableDataInfo provcaptureList(OdsRtSzdnSnapshotFlowProvcaptureAddcode query) {
        return provcaptureController.list(query);
    }

    @GetMapping("/base/provcapture/{bigId}")
    public AjaxResult provcaptureDetail(@PathVariable("bigId") Long bigId) {
        return provcaptureController.getInfo(bigId);
    }

    @GetMapping("/base/stationcapture/list")
    public TableDataInfo stationcaptureList(OdsRtSzdnSnapshotFlowStationcaptureAddcode query) {
        return stationcaptureController.list(query);
    }

    @GetMapping("/base/stationcapture/{bigId}")
    public AjaxResult stationcaptureDetail(@PathVariable("bigId") Long bigId) {
        return stationcaptureController.getInfo(bigId);
    }

    @GetMapping("/base/vehicleweight/list")
    public TableDataInfo vehicleWeightList(OdsSzdnProvinceBorderVehicleWeightNewstructure query) {
        return vehicleWeightController.list(query);
    }

    @GetMapping("/base/vehicleweight/{dataSource}")
    public AjaxResult vehicleWeightDetail(@PathVariable("dataSource") String dataSource) {
        return vehicleWeightController.getInfo(dataSource);
    }

    @GetMapping("/base/feeGantry/list")
    public TableDataInfo feeGantryList(OdsLwzxsfsjFeeGantryFusion01 query) {
        return feeGantryController.list(query);
    }

    @GetMapping("/base/feeGantry/{bigId}")
    public OdsLwzxsfsjFeeGantryFusion01 feeGantryDetail(@PathVariable("bigId") String bigId) {
        return feeGantryController.getInfo(bigId);
    }

    @GetMapping("/base/feeStationEnter/list")
    public TableDataInfo feeStationEnterList(OdsLwzxsfsjFeeStationEnter01 query) {
        return feeStationEnterController.list(query);
    }

    @GetMapping("/base/feeStationEnter/{bigId}")
    public AjaxResult feeStationEnterDetail(@PathVariable("bigId") Long bigId) {
        return feeStationEnterController.getInfo(bigId);
    }

    @GetMapping("/base/feestationexit/list")
    public TableDataInfo feeStationExitList(OdsLwzxsfsjFeeStationExit01 query) {
        return feeStationExitController.list(query);
    }

    @GetMapping("/base/feestationexit/{bigId}")
    public AjaxResult feeStationExitDetail(@PathVariable("bigId") String bigId) {
        return feeStationExitController.getInfo(bigId);
    }

    @GetMapping("/manager/fwqclls/list")
    public TableDataInfo serviceAreaFlowList(OdsCxztFwqclls query) {
        return fwqcllsController.list(query);
    }

    @GetMapping("/manager/fwqclls/{bigId}")
    public AjaxResult serviceAreaFlowDetail(@PathVariable("bigId") Long bigId) {
        return fwqcllsController.getInfo(bigId);
    }

    // ---------------- 基础字典 ----------------

    @GetMapping("/base/org/list")
    public TableDataInfo orgList(OdsYhglVBaseOrg query) {
        return orgController.list(query);
    }

    @GetMapping("/base/org/{id}")
    public AjaxResult orgDetail(@PathVariable("id") String id) {
        return orgController.getInfo(Integer.valueOf(id));
    }

    @GetMapping("/base/org/listAll")
    public List<OdsYhglVBaseOrg> orgListAll() {
        return orgController.getListAll();
    }

    @GetMapping("/base/section/list")
    public TableDataInfo sectionList(OdsSzdnSection query) {
        return sectionController.list(query);
    }

    @GetMapping("/base/section/{id}")
    public AjaxResult sectionDetail(@PathVariable("id") String id) {
        return sectionController.getInfo(Integer.valueOf(id));
    }

    @GetMapping("/base/section/listAll")
    public List<OdsSzdnSection> sectionListAll() {
        return sectionController.getListAll();
    }

    @GetMapping("/base/gantry/list")
    public TableDataInfo gantryList(OdsSzdnGantry query) {
        return gantryController.list(query);
    }

    @GetMapping("/base/gantry/{id}")
    public AjaxResult gantryDetail(@PathVariable("id") String id) {
        return gantryController.getInfo(Integer.valueOf(id));
    }

    @GetMapping("/base/gantry/listAll")
    public List<OdsSzdnGantry> gantryListAll() {
        return gantryController.getListAll();
    }

    @GetMapping("/base/fwqjcxx/list")
    public TableDataInfo serviceAreaList(DwdLcztFwqjcxx query) {
        return fwqjcxxController.list(query);
    }

    @GetMapping("/base/fwqjcxx/{agentPk}")
    public AjaxResult serviceAreaDetail(@PathVariable("agentPk") String agentPk) {
        return fwqjcxxController.getInfo(agentPk);
    }

    @GetMapping("/base/fwqjcxx/listAll")
    public List<DwdLcztFwqjcxx> serviceAreaListAll() {
        return fwqjcxxController.getListAll();
    }

    @GetMapping("/base/sfsjcxx/list")
    public TableDataInfo tollBoothList(DwdLcztSfsjcxx query) {
        return sfsjcxxController.list(query);
    }

    @GetMapping("/base/sfsjcxx/{agentPk}")
    public AjaxResult tollBoothDetail(@PathVariable("agentPk") String agentPk) {
        return sfsjcxxController.getInfo(agentPk);
    }

    @GetMapping("/base/sfsjcxx/listAll")
    public List<DwdLcztSfsjcxx> tollBoothListAll() {
        return sfsjcxxController.getListAll();
    }

    @GetMapping("/base/sfzjcxx/list")
    public TableDataInfo tollLocationList(DwdLcztSfzjcxx query) {
        return sfzjcxxController.list(query);
    }

    @GetMapping("/base/sfzjcxx/{agentPk}")
    public AjaxResult tollLocationDetail(@PathVariable("agentPk") String agentPk) {
        return sfzjcxxController.getInfo(agentPk);
    }

    @GetMapping("/base/sfzjcxx/listAll")
    public List<DwdLcztSfzjcxx> tollLocationListAll() {
        return sfzjcxxController.getListAll();
    }

    @GetMapping("/base/toll/list")
    public TableDataInfo tollList(OdsSzdnToll query) {
        return tollController.list(query);
    }

    @GetMapping("/base/toll/{id}")
    public AjaxResult tollDetail(@PathVariable("id") String id) {
        return tollController.getInfo(Integer.valueOf(id));
    }

    @GetMapping("/base/toll/listAll")
    public List<OdsSzdnToll> tollListAll() {
        return tollController.getListAll();
    }
}
