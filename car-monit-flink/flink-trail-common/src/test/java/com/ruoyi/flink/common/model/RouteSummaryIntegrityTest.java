/*
 * @description 途经摘要完整性回归测试（对抗性独立审核 A-B1 / A-B4）。
 *              A-B1：roads/orgs 超过 MAX_ENTRIES 后必须置 route_truncated=true，
 *                    否则前端会误以为轨迹只经过前 64 项。
 *              A-B4：BORDER 类型的 name 来自路网快照的 borderName，DB 字典叠加
 *                    时不能被普通门架名覆盖，否则省界显示名丢失。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.common.model;

import com.ruoyi.flink.common.dict.Dictionary;
import com.ruoyi.flink.common.network.RoadNetwork;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class RouteSummaryIntegrityTest {

    /** A-B1：仅 roads/orgs 超长（sections/gantries 各 1 项）也必须置 truncated。 */
    @Test
    void roadsAndOrgsOverflowMustSetTruncated() {
        RoadNetwork net = new RoadNetwork();
        net.setVersion(1);
        List<RoadNetwork.Gantry> gantries = new ArrayList<>();
        // 关键：门架名和路段名都复用同一值，这样 gantries/sections 去重后各只有 1 项，
        // 不会触发旧代码里 gantry 超 MAX_ENTRIES 置 truncated 的分支（否则本测试是假测试）。
        // 只有 road/org 各不相同（71 个 > 64），专门验证 roads/orgs 超长时置位。
        for (int i = 0; i <= 70; i++) {
            String code = String.format("G%03d", i);
            gantries.add(gantry(code, "同一门架名", "路段-" + i, "中心-" + i));
        }
        net.setGantries(gantries);
        Dictionary dict = Dictionary.fromNetwork(net);

        List<TrailPoint> points = new ArrayList<>();
        for (RoadNetwork.Gantry g : gantries) {
            TrailPoint p = new TrailPoint();
            p.setLocationId(g.getCode());
            p.setLocationCode("gantry:" + g.getCode());
            points.add(p);
        }

        TrailRouteSummary summary = TrailRouteSummary.of(points, dict);
        // 前置断言：gantries/sections 各只有 1 项（去重后），确实未超上限
        assertThat(summary.gantries()).hasSize(1);
        assertThat(summary.sections()).hasSize(1);
        assertThat(summary.roads()).hasSize(TrailRouteSummary.MAX_ENTRIES);
        assertThat(summary.orgs()).hasSize(TrailRouteSummary.MAX_ENTRIES);
        assertThat(summary.truncated())
                .as("roads/orgs 超长必须置 truncated，否则前端误以为途经列表完整")
                .isTrue();
    }

    /** A-B4：BORDER 的 borderName 不能被 DB 叠加的普通门架名覆盖。 */
    @Test
    void borderNameMustSurviveDbOverlay() {
        RoadNetwork.Gantry g = new RoadNetwork.Gantry();
        g.setCode("BORDER001");
        g.setBorder(true);
        g.setBorderName("赣粤省界（寻乌）");
        g.setName("寻乌门架");
        LocationInfo snapshot = LocationInfo.fromGantry(g);
        assertThat(snapshot.getType()).isEqualTo(LocationInfo.Type.BORDER);
        assertThat(snapshot.getName()).isEqualTo("赣粤省界（寻乌）");

        // 模拟 DB 字典项：普通门架名 + 非 BORDER 类型
        LocationInfo db = new LocationInfo();
        db.setType(LocationInfo.Type.GANTRY);
        db.setName("数据库门架名");
        db.setSectionName("补全省段名");

        snapshot.overlayFrom(db);

        assertThat(snapshot.getType()).isEqualTo(LocationInfo.Type.BORDER);
        assertThat(snapshot.getName())
                .as("BORDER 的 name 是 borderName，不能被 DB 门架名覆盖")
                .isEqualTo("赣粤省界（寻乌）");
        // 其它字段仍应正常补全
        assertThat(snapshot.getSectionName()).isEqualTo("补全省段名");
    }

    private static RoadNetwork.Gantry gantry(String code, String name, String road, String org) {
        RoadNetwork.Gantry g = new RoadNetwork.Gantry();
        g.setCode(code);
        g.setName(name);
        g.setRoadCode("R-" + road);
        g.setRoadName(road);
        g.setSectionCode("S-" + code);
        g.setSectionName("固定路段名");
        g.setOrgCode("O-" + org);
        g.setOrgName(org);
        return g;
    }
}
