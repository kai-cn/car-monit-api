package com.ruoyi.base.controller;

import com.ruoyi.base.domain.TrailBo;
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

/**
 * 轨迹点回查接口（67/68 号设计 P3）。
 *
 * <p>pointUuid 即来源流水的业务键：收费三表=cid（32 位 hex），抓拍五表=datauuid（UUIDv7）。
 * 给定 pointUuid + stateType 反查原始流水，回填设备编号/图片/车牌颜色等轨迹点展示字段。
 * 未传 stateType 时按 8 类来源依次尝试。</p>
 */
@RestController
@RequestMapping("/trail")
public class TrailPointController extends BaseController {

    @Autowired
    private ISysUtilService sysUtilService;

    @GetMapping("/point/{pointUuid}")
    public AjaxResult getPoint(@PathVariable("pointUuid") String pointUuid,
                               @RequestParam(value = "stateType", required = false) String stateType) {
        if (CommonUtil.isBlank(pointUuid)) {
            return AjaxResult.error("pointUuid 不能为空");
        }
        TrailBo query = new TrailBo();
        query.setPointUuid(pointUuid.trim());
        if (stateType != null) {
            String st = stateType.trim();
            if (st.startsWith("ZdTrails:")) {
                st = st.substring("ZdTrails:".length());
            }
            query.setStateType(st);
        }
        return AjaxResult.success(sysUtilService.getByTrailBo(query));
    }
}
