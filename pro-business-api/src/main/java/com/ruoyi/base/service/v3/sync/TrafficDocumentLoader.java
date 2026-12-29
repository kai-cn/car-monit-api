package com.ruoyi.base.service.v3.sync;

import com.ruoyi.base.service.v3.model.TrafficTable;
import com.ruoyi.base.service.v3.query.TrafficTimeUtils;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.util.Map;
import java.util.concurrent.TimeUnit;

/**
 * 按主键回查 GaussDB 行，供“Outbox payload 为空”的同步事件兜底。
 * 查询窗口限制在事件时间 ±1 天，保证分区裁剪。
 *
 * <p>opt2 适配：主表列名统一为物理列（plate/gantry_id/section_id...），通过 ODS 基础表
 * LEFT JOIN 投影回 ES 文档构建器所需的历史字段别名；流水外键直接存 ODS 主键。</p>
 */
@Slf4j
@Service
public class TrafficDocumentLoader {

    /** 抓拍主表投影（含维度名称/编码与码表文本，保持 V3 文档字段契约） */
    static final String SNAPSHOT_SELECT =
            "SELECT t.big_id, t.datauuid::text AS datauuid, t.snapshottime, t.receivedtime, t.loadtime, "
            + "t.plate AS platenumber, t.plate_color AS platecolorcode, "
            + "CASE t.plate_color WHEN 0 THEN '未知' WHEN 1 THEN '蓝色' WHEN 2 THEN '黄色' "
            + "WHEN 3 THEN '黑色' WHEN 4 THEN '白色' WHEN 5 THEN '绿色' WHEN 94 THEN '渐变绿底黑字' "
            + "ELSE t.plate_color::text END AS platecolor, "
            + "t.plate_type AS platetypecode, t.plate_confidence AS plateconfidence, "
            + "t.lon, t.lat, jl_data01.opt2_int2ip(t.device_ip) AS deviceip, "
            + "t.siteid, t.laneid, t.direction AS cardirection, t.gradelevel, "
            + "t.snap_picture_path AS snappicturepath, "
            + "(SELECT cm.raw_value FROM jl_data01.opt2_code_map cm "
            + " WHERE cm.domain='datasource' AND cm.code=t.datasource LIMIT 1) AS datasource, "
            + "(SELECT cm.raw_value FROM jl_data01.opt2_code_map cm "
            + " WHERE cm.domain='cameratype' AND cm.code=t.cameratype LIMIT 1) AS cameratype, "
            + "(SELECT cm.raw_value FROM jl_data01.opt2_code_map cm "
            + " WHERE cm.domain='car_brand' AND cm.code=t.car_brand LIMIT 1) AS carbrand, "
            + "t.car_color::text AS carcolorcode, t.car_color::text AS carcolor, "
            + "t.car_type::text AS cartypecode, t.car_type::text AS cartype, "
            + "dg.gantry_code AS gantrycode, dg.gantry_name AS gantryname, "
            + "dg.hex_code AS hexcode, dg.pile_no AS pileno, "
            + "ds.section_code AS sectioncode, ds.section_name AS sectionname, "
            + "COALESCE(dg.road_code, ds.road_code) AS roadcode, "
            + "COALESCE(ds.road_name, (SELECT s2.road_name FROM jl_data01.ods_szdn_section s2 WHERE s2.road_code = COALESCE(dg.road_code, ds.road_code) LIMIT 1)) AS roadname, "
            + "dt.toll_code AS tollcode, dt.toll_name AS tollname, "
            + "dor.org_code AS orgcode, dor.org_name AS orgname ";

    static final String SNAPSHOT_FROM =
            "FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t "
            + "LEFT JOIN jl_data01.ods_szdn_gantry dg ON dg.id = t.gantry_id "
            + "LEFT JOIN jl_data01.ods_szdn_section ds ON ds.id = COALESCE(t.section_id, (SELECT s.id FROM jl_data01.ods_szdn_section s WHERE s.section_code = dg.section_code LIMIT 1)) "
            + "LEFT JOIN jl_data01.ods_szdn_toll dt ON dt.id = COALESCE(t.toll_id, (SELECT tl.id FROM jl_data01.ods_szdn_toll tl WHERE tl.toll_code = dg.toll_code LIMIT 1)) "
            + "LEFT JOIN jl_data01.ods_yhgl_v_base_org dor ON dor.id = COALESCE(t.org_id, (SELECT o.id FROM jl_data01.ods_yhgl_v_base_org o WHERE o.org_code = COALESCE(dt.org_code, dg.org_code) LIMIT 1)) ";

    /** 收费主表+扩展表投影（金额列单位：分，原值透传） */
    static final String FEE_SELECT =
            "SELECT t.big_id, t.transtime, t.lastgantrytime, t.entime, t.lastgantrytime AS extime, "
            + "t.plate AS vehicleplate, t.cid, t.pass_state AS passstate, "
            + "t.gantry_type AS gantrytype, t.media_type AS mediatype, "
            + "t.deal_status AS dealstatus, t.match_status AS matchstatus, "
            + "t.gantry_order_num AS gantryordernum, t.axle_count AS axlecount, "
            + "e.vehicle_height AS vehiclehight, t.vehicle_class AS envehicleclass, "
            + "t.vehicle_type AS envehicletype, t.total_weight AS enweight, "
            + "t.fee, t.pay_fee AS payfee, t.discount_fee AS discountfee, "
            + "t.fee_mileage AS feemileage, t.trans_fee AS transfee, "
            + "t.terminal_no, t.terminal_trans_no, t.entry_lane_type, "
            + "t.entry_lane_id AS entolllaneid, ent.toll_code AS entollstationid, "
            + "ent.toll_name AS entollstationname, "
            + "dg.gantry_code AS gantryid, dg.gantry_code AS gantrycode, "
            + "dg.gantry_name AS gantryname, ds.section_code AS sectioncode, "
            + "ds.section_name AS sectionname, COALESCE(dg.road_code, ds.road_code) AS roadcode, "
            + "COALESCE(ds.road_name, (SELECT s2.road_name FROM jl_data01.ods_szdn_section s2 WHERE s2.road_code = COALESCE(dg.road_code, ds.road_code) LIMIT 1)) AS roadname, "
            + "dt.toll_code AS tollcode, dt.toll_name AS tollname, "
            + "dor.org_code AS orgcode, dor.org_name AS orgname ";

    static final String FEE_FROM =
            "FROM jl_data01.ods_lwzxsfsj_fee_records_01 t "
            + "LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id "
            + "LEFT JOIN jl_data01.ods_szdn_gantry dg ON dg.id = t.gantry_id "
            + "LEFT JOIN jl_data01.ods_szdn_section ds ON ds.section_code = dg.section_code "
            + "LEFT JOIN jl_data01.ods_szdn_toll dt ON dt.id = (SELECT tl.id FROM jl_data01.ods_szdn_toll tl WHERE tl.toll_code = dg.toll_code LIMIT 1) "
            + "LEFT JOIN jl_data01.ods_yhgl_v_base_org dor ON dor.org_code = COALESCE(dt.org_code, dg.org_code) "
            + "LEFT JOIN jl_data01.ods_szdn_toll ent ON ent.id = t.entry_station_id ";

    /** 轨迹拟合投影（cid 输出 32 位 hex，trailpoints 输出 PG text[] 字面量供文档摘要解析） */
    static final String TRAIL_SELECT =
            "SELECT right(replace(t.cid::text, '-', ''), 32) AS cid, t.extime, t.entime, "
            + "t.plate AS envehicleid, t.plate AS exvehicleid, "
            + "t.en_axle_count AS enaxlecount, t.en_vehicle_class AS envehicleclass, "
            + "t.en_vehicle_type AS envehicletype, t.ex_vehicle_class AS exvehicleclass, "
            + "t.ex_vehicle_type AS exvehicletype, t.en_weight AS enweight, "
            + "t.ex_weight AS exweight, t.en_lane_id AS entolllaneid, "
            + "t.ex_lane_id AS extolllaneid, ent.toll_code AS entollstationid, "
            + "ext.toll_code AS extollstationid, ent.toll_name AS entollstationname, "
            + "ext.toll_name AS extollstationname, t.trail_type AS trailtype, "
            + "array(SELECT jsonb_array_elements_text("
            + "jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate)::jsonb))::text AS trailpoints ";

    static final String TRAIL_FROM =
            "FROM jl_data01.zdata_trail_fitting t "
            + "LEFT JOIN jl_data01.ods_szdn_toll ent ON ent.id = t.en_station_id "
            + "LEFT JOIN jl_data01.ods_szdn_toll ext ON ext.id = t.ex_station_id ";

    private final JdbcTemplate jdbc;

    public TrafficDocumentLoader(DataSource dataSource) {
        this.jdbc = new JdbcTemplate(dataSource);
        this.jdbc.setQueryTimeout(10);
    }

    public Map<String, Object> loadByPk(TrafficTable table, String pk, Long eventTime) {
        if (pk == null || pk.trim().isEmpty() || eventTime == null) {
            return null;
        }
        long from = eventTime - TimeUnit.DAYS.toMillis(1);
        long to = eventTime + TimeUnit.DAYS.toMillis(1);
        String sql;
        String key = pk.trim();
        switch (table) {
            case SNAPSHOT:
                if (!key.matches("\\d+")) {
                    return null;
                }
                sql = SNAPSHOT_SELECT + SNAPSHOT_FROM
                        + "WHERE t.big_id = CAST(? AS bigint) AND t.snapshottime >= ? AND t.snapshottime < ? LIMIT 1";
                break;
            case FEE:
                if (!key.matches("\\d+")) {
                    return null;
                }
                sql = FEE_SELECT + FEE_FROM
                        + "WHERE t.big_id = CAST(? AS bigint) AND t.transtime >= ? AND t.transtime < ? LIMIT 1";
                break;
            case TRAIL:
                String hex = key.replace("-", "");
                if (!hex.matches("[0-9a-fA-F]{32}")) {
                    return null;
                }
                key = hex.toLowerCase();
                sql = TRAIL_SELECT + TRAIL_FROM
                        + "WHERE t.cid = ?::uuid AND t.extime >= ? AND t.extime < ? LIMIT 1";
                break;
            default:
                return null;
        }
        try {
            return jdbc.queryForMap(sql, key,
                    TrafficTimeUtils.toDbTimestamp(from), TrafficTimeUtils.toDbTimestamp(to));
        } catch (EmptyResultDataAccessException e) {
            return null;
        } catch (Exception e) {
            log.warn("[V3同步] 回查失败 table={}, pk={}: {}", table, pk, e.getMessage());
            return null;
        }
    }
}
