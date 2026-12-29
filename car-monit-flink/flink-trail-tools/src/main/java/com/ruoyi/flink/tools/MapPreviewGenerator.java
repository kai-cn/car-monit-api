/*
 * @description 轨迹地图预览生成器。把 zdata_trail_fitting 中的轨迹点渲染成自包含 HTML/SVG，
 *              用于人工确认「轨迹点聚合后能在地图上画出完整且合理的路线」。
 *              不依赖任何在线地图服务，离线可打开，适合作为验收证据随 CI artifact 归档。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.network.RoadNetwork;

import java.io.File;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/**
 * 地图预览生成器。
 */
public final class MapPreviewGenerator {

    private static final String[] COLORS = {
            "#c0392b", "#2980b9", "#27ae60", "#8e44ad", "#d35400", "#16a085",
            "#2c3e50", "#c2185b", "#7f8c8d", "#f39c12"
    };

    private MapPreviewGenerator() {
    }

    /**
     * 生成 HTML。
     *
     * @param conn    数据库连接
     * @param schema  schema
     * @param limit   最多渲染多少条轨迹
     * @param output  输出文件
     */
    public static void generate(Connection conn, String schema, int limit, File output) throws Exception {
        List<Track> tracks = loadTracks(conn, schema, limit);
        RoadNetwork network = loadNetwork();
        String html = render(tracks, network);
        File parent = output.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        try (Writer writer = new OutputStreamWriter(Files.newOutputStream(output.toPath()), StandardCharsets.UTF_8)) {
            writer.write(html);
        }
    }

    private static RoadNetwork loadNetwork() {
        try (java.io.InputStream in = MapPreviewGenerator.class.getResourceAsStream("/road-network.json")) {
            return in == null ? null : RoadNetwork.fromJson(in);
        } catch (Exception e) {
            return null;
        }
    }

    private static List<Track> loadTracks(Connection conn, String schema, int limit) throws Exception {
        List<Track> tracks = new ArrayList<Track>();
        String sql = "SELECT replace(cid::text, '-', ''), plate, plate, entime, extime, trail_type,"
                + " jl_data01.opt2_trailpoints_json(trailpoints_bin, plate)"
                + " FROM " + schema + ".zdata_trail_fitting"
                + " WHERE point_count >= 2 AND trailpoints_bin IS NOT NULL ORDER BY extime DESC LIMIT " + limit;
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                Track track = new Track();
                track.cid = rs.getString(1);
                track.plate = rs.getString(3) != null ? rs.getString(3) : rs.getString(2);
                track.enterTime = String.valueOf(rs.getTimestamp(4));
                track.exitTime = String.valueOf(rs.getTimestamp(5));
                track.trailType = rs.getInt(6);
                String decoded = rs.getString(7);
                com.fasterxml.jackson.databind.JsonNode arr = com.ruoyi.flink.common.util.Json.readTree(decoded);
                String[] elements = new String[arr.size()];
                for (int i = 0; i < arr.size(); i++) {
                    elements[i] = arr.get(i).toString();
                }
                for (TrailPoint point : TrailPointCodec.decodeAll(elements)) {
                    if (point.getLon() != null && point.getLat() != null) {
                        track.points.add(point);
                    }
                }
                if (track.points.size() >= 2) {
                    tracks.add(track);
                }
            }
        }
        return tracks;
    }

    private static String render(List<Track> tracks, RoadNetwork network) {
        double minLon = 180, maxLon = 0, minLat = 90, maxLat = 0;
        for (Track track : tracks) {
            for (TrailPoint point : track.points) {
                minLon = Math.min(minLon, point.getLon());
                maxLon = Math.max(maxLon, point.getLon());
                minLat = Math.min(minLat, point.getLat());
                maxLat = Math.max(maxLat, point.getLat());
            }
        }
        if (minLon > maxLon) {
            minLon = 113.5;
            maxLon = 118.5;
            minLat = 24.5;
            maxLat = 30.0;
        }
        double padLon = Math.max(0.05, (maxLon - minLon) * 0.06);
        double padLat = Math.max(0.05, (maxLat - minLat) * 0.06);
        minLon -= padLon;
        maxLon += padLon;
        minLat -= padLat;
        maxLat += padLat;

        int width = 1400;
        int height = 900;
        StringBuilder sb = new StringBuilder();
        sb.append("<!DOCTYPE html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">")
                .append("<title>轨迹拟合结果地图预览</title><style>")
                .append("body{margin:0;background:#f5f7fa;font-family:'Microsoft YaHei',Arial,sans-serif;color:#2c3e50}")
                .append("header{padding:16px 24px;background:#fff;border-bottom:1px solid #e1e8ed}")
                .append("h1{font-size:18px;margin:0 0 6px} .meta{font-size:12px;color:#7f8c8d}")
                .append(".wrap{display:flex;gap:16px;padding:16px}")
                .append(".map{background:#fff;border:1px solid #e1e8ed;border-radius:8px;flex:1}")
                .append(".legend{width:320px;background:#fff;border:1px solid #e1e8ed;border-radius:8px;padding:12px;max-height:860px;overflow:auto;font-size:12px}")
                .append(".legend div{padding:6px 0;border-bottom:1px dashed #ecf0f1}")
                .append(".dot{display:inline-block;width:10px;height:10px;border-radius:50%;margin-right:6px}")
                .append("</style></head><body>")
                .append("<header><h1>车辆轨迹拟合结果（zdata_trail_fitting.trailpoints）</h1>")
                .append("<div class=\"meta\">渲染轨迹 ").append(tracks.size())
                .append(" 条 · 灰色为路网门架连线 · 彩色为实际拟合轨迹 · 圆点为门架/收费站/服务区抓拍点</div></header>")
                .append("<div class=\"wrap\"><div class=\"map\">");

        sb.append("<svg width=\"").append(width).append("\" height=\"").append(height)
                .append("\" viewBox=\"0 0 ").append(width).append(' ').append(height).append("\">");
        sb.append("<rect width=\"100%\" height=\"100%\" fill=\"#fbfdff\"/>");

        if (network != null) {
            for (RoadNetwork.Road road : network.getRoads()) {
                for (int direction = 0; direction < 2; direction++) {
                    List<RoadNetwork.Gantry> gantries = new ArrayList<RoadNetwork.Gantry>();
                    for (RoadNetwork.Gantry g : network.getGantries()) {
                        if (g.getRoadCode().equals(road.getCode()) && g.getDirection() == direction) {
                            gantries.add(g);
                        }
                    }
                    gantries.sort(Comparator.comparingDouble(RoadNetwork.Gantry::getMileageKm));
                    StringBuilder path = new StringBuilder();
                    for (int i = 0; i < gantries.size(); i++) {
                        RoadNetwork.Gantry g = gantries.get(i);
                        double x = projectX(g.getLon(), minLon, maxLon, width);
                        double y = projectY(g.getLat(), minLat, maxLat, height);
                        path.append(i == 0 ? "M" : "L").append(fmt(x)).append(' ').append(fmt(y)).append(' ');
                    }
                    sb.append("<path d=\"").append(path.toString().trim())
                            .append("\" fill=\"none\" stroke=\"#dfe6ec\" stroke-width=\"3\"/>");
                }
            }
        }

        int index = 0;
        for (Track track : tracks) {
            String color = COLORS[index % COLORS.length];
            StringBuilder path = new StringBuilder();
            for (int i = 0; i < track.points.size(); i++) {
                TrailPoint point = track.points.get(i);
                double x = projectX(point.getLon(), minLon, maxLon, width);
                double y = projectY(point.getLat(), minLat, maxLat, height);
                path.append(i == 0 ? "M" : "L").append(fmt(x)).append(' ').append(fmt(y)).append(' ');
            }
            sb.append("<path d=\"").append(path.toString().trim())
                    .append("\" fill=\"none\" stroke=\"").append(color)
                    .append("\" stroke-width=\"2.2\" stroke-linejoin=\"round\" stroke-linecap=\"round\" opacity=\"0.9\"/>");
            for (TrailPoint point : track.points) {
                double x = projectX(point.getLon(), minLon, maxLon, width);
                double y = projectY(point.getLat(), minLat, maxLat, height);
                sb.append("<circle cx=\"").append(fmt(x)).append("\" cy=\"").append(fmt(y))
                        .append("\" r=\"2.4\" fill=\"").append(color).append("\"/>");
            }
            index++;
        }
        sb.append("</svg></div><div class=\"legend\">");
        index = 0;
        for (Track track : tracks) {
            String color = COLORS[index % COLORS.length];
            sb.append("<div><span class=\"dot\" style=\"background:").append(color).append("\"></span>")
                    .append("<b>").append(track.plate == null ? "-" : track.plate).append("</b>")
                    .append(" · ").append(track.points.size()).append(" 点 · ")
                    .append(track.trailType == 1 ? "完整" : "不完整")
                    .append("<br/><span style=\"color:#95a5a6\">").append(track.cid).append("</span>")
                    .append("<br/><span style=\"color:#95a5a6\">").append(track.enterTime)
                    .append(" → ").append(track.exitTime).append("</span></div>");
            index++;
        }
        sb.append("</div></div></body></html>");
        return sb.toString();
    }

    private static double projectX(double lon, double minLon, double maxLon, int width) {
        return (lon - minLon) / (maxLon - minLon) * (width - 40) + 20;
    }

    private static double projectY(double lat, double minLat, double maxLat, int height) {
        return height - ((lat - minLat) / (maxLat - minLat) * (height - 40) + 20);
    }

    private static String fmt(double value) {
        return String.format(java.util.Locale.ROOT, "%.2f", value);
    }

    private static final class Track {
        private String cid;
        private String plate;
        private String enterTime;
        private String exitTime;
        private int trailType;
        private final List<TrailPoint> points = new ArrayList<TrailPoint>();
    }
}
