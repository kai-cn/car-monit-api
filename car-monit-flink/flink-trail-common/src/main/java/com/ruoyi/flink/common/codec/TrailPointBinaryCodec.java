/*
 * @description 轨迹点二进制编解码（opt2 codec v2，兼容 v1 旧行）。
 *              v2 布局与 Python 侧 car-monit-lakehouse/scripts/pg18-flow-opt.py
 *              encode_trailpoints_v2 / migrate_opt2.py 逐字节一致：
 *                byte0=0x02, byte1=N；
 *                每点：dt_ms(zigzag varint；首点绝对，后续相对前一点)
 *                       point_uuid 16B
 *                       loc_id (uvarint)
 *                       lon_i/lat_i（首点绝对 zigzag varint，后续相对前一点）
 *                       speed 1B（0..254；255 表示 null/-1）
 *                       packed 1B：bit0-1 state, bit2-3 direction, bit4-5 flags
 *              flags bit0 = 扩展 state 高位（6 类 stateType 无损编码），bit1 = 坐标缺失。
 *              v1 布局（41B/点，大端）：int64 t_ms + 16B uuid + int32 loc_id +
 *                       int32 lon_i + int32 lat_i + int16 speed + uint8 state +
 *                       uint8 direction + uint8 flags。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.codec;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.TrailPoint;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.List;

/**
 * 轨迹点二进制编解码器（v1/v2）。
 */
public final class TrailPointBinaryCodec {

    public static final int VERSION_V1 = 1;
    public static final int VERSION_V2 = 2;
    /** v3：8 态（state3|dir2|flags3），与 SQL opt2_trailpoints_json v3 分支逐字节一致。 */
    public static final int VERSION_V3 = 3;

    private static final int V1_POINT_SIZE = 41;

    private TrailPointBinaryCodec() {
    }

    /** 二进制轨迹点（v1/v2 统一模型）。 */
    public static final class BinaryPoint {
        /** 采集时间（Unix 毫秒）。 */
        private long tMs;
        /** point_uuid 原始 16 字节。 */
        private byte[] uuid16;
        /** 位置字典 id（dim_location.location_id）。 */
        private long locId;
        /** 经度 × 1e6。 */
        private int lonI;
        /** 纬度 × 1e6。 */
        private int latI;
        /** 速度 km/h；-1 表示缺失。 */
        private int speed;
        /** 2 位 state（低 2 位）。 */
        private int state;
        /** 2 位方向。 */
        private int direction;
        /** 2 位 flags（bit0=state 高位，bit1=坐标缺失）。 */
        private int flags;

        public BinaryPoint() {
        }

        public BinaryPoint(long tMs, byte[] uuid16, long locId, int lonI, int latI,
                           int speed, int state, int direction, int flags) {
            this.tMs = tMs;
            this.uuid16 = uuid16;
            this.locId = locId;
            this.lonI = lonI;
            this.latI = latI;
            this.speed = speed;
            this.state = state;
            this.direction = direction;
            this.flags = flags;
        }

        public long getTMs() {
            return tMs;
        }

        public void setTMs(long tMs) {
            this.tMs = tMs;
        }

        public byte[] getUuid16() {
            return uuid16;
        }

        public void setUuid16(byte[] uuid16) {
            this.uuid16 = uuid16;
        }

        public long getLocId() {
            return locId;
        }

        public void setLocId(long locId) {
            this.locId = locId;
        }

        public int getLonI() {
            return lonI;
        }

        public void setLonI(int lonI) {
            this.lonI = lonI;
        }

        public int getLatI() {
            return latI;
        }

        public void setLatI(int latI) {
            this.latI = latI;
        }

        public int getSpeed() {
            return speed;
        }

        public void setSpeed(int speed) {
            this.speed = speed;
        }

        public int getState() {
            return state;
        }

        public void setState(int state) {
            this.state = state;
        }

        public int getDirection() {
            return direction;
        }

        public void setDirection(int direction) {
            this.direction = direction;
        }

        public int getFlags() {
            return flags;
        }

        public void setFlags(int flags) {
            this.flags = flags;
        }

        /** 完整 state 索引（0..5），与 SQL opt2_trailpoints_json 的 sidx 口径一致。 */
        public int stateIndex() {
            return (state & 3) | ((flags & 1) << 2);
        }

        public boolean coordinateMissing() {
            return (flags & 2) != 0;
        }
    }

    /** 位置解析结果：dim_location 的数值 id 与回退坐标（×1e6）。 */
    public static final class ResolvedLocation {
        private final long locationId;
        private final Integer lon1e6;
        private final Integer lat1e6;

        public ResolvedLocation(long locationId, Integer lon1e6, Integer lat1e6) {
            this.locationId = locationId;
            this.lon1e6 = lon1e6;
            this.lat1e6 = lat1e6;
        }

        public long getLocationId() {
            return locationId;
        }

        public Integer getLon1e6() {
            return lon1e6;
        }

        public Integer getLat1e6() {
            return lat1e6;
        }
    }

    /** 把轨迹点的 locationId/locationCode 解析为 dim_location.location_id。 */
    public interface LocationResolver {
        /**
         * @return 解析结果；返回 null 表示该点无法定位（与迁移脚本口径一致：跳过该点）
         */
        ResolvedLocation resolve(TrailPoint point);
    }

    // ------------------------------------------------------------------
    // v2 编码 / 解码
    // ------------------------------------------------------------------

    /** 编码为 v2 字节流（与 Python encode_trailpoints_v2 逐字节一致）。 */
    public static byte[] encodeV2(List<BinaryPoint> points) {
        if (points == null) {
            points = new ArrayList<BinaryPoint>();
        }
        if (points.size() > 255) {
            throw new IllegalArgumentException("codec v2 单条轨迹点数不能超过 255，实际 " + points.size());
        }
        ByteArrayBuilder out = new ByteArrayBuilder(2 + points.size() * 32);
        out.write(VERSION_V2);
        out.write(points.size());
        Long prevT = null;
        int prevLon = 0;
        int prevLat = 0;
        for (BinaryPoint p : points) {
            byte[] uuid = p.getUuid16();
            if (uuid == null || uuid.length != 16) {
                throw new IllegalArgumentException("point uuid 必须为 16 字节");
            }
            long t = p.getTMs();
            putUVarint(out, zigzag(prevT == null ? t : t - prevT));
            out.write(uuid);
            putUVarint(out, p.getLocId());
            int lon = p.getLonI();
            int lat = p.getLatI();
            putUVarint(out, zigzag(prevT == null ? lon : (long) lon - prevLon));
            putUVarint(out, zigzag(prevT == null ? lat : (long) lat - prevLat));
            int spd = p.getSpeed();
            out.write(spd < 0 ? 255 : Math.min(spd, 254));
            out.write((p.getState() & 3) | ((p.getDirection() & 3) << 2) | ((p.getFlags() & 3) << 4));
            prevT = t;
            prevLon = lon;
            prevLat = lat;
        }
        return out.toByteArray();
    }

    /** 解码 v2 字节流。 */
    public static List<BinaryPoint> decodeV2(byte[] blob) {
        if (blob == null || blob.length < 2 || (blob[0] & 0xFF) != VERSION_V2) {
            throw new IllegalArgumentException("bad trailpoints v2 codec version");
        }
        int n = blob[1] & 0xFF;
        int[] off = new int[]{2};
        List<BinaryPoint> out = new ArrayList<BinaryPoint>(n);
        Long prevT = null;
        int prevLon = 0;
        int prevLat = 0;
        for (int i = 0; i < n; i++) {
            long dt = unzigzag(getUVarint(blob, off));
            long t = prevT == null ? dt : prevT + dt;
            if (off[0] + 16 > blob.length) {
                throw new IllegalArgumentException("truncated uuid");
            }
            byte[] uuid = new byte[16];
            System.arraycopy(blob, off[0], uuid, 0, 16);
            off[0] += 16;
            long loc = getUVarint(blob, off);
            long dlon = unzigzag(getUVarint(blob, off));
            long dlat = unzigzag(getUVarint(blob, off));
            int lon = prevT == null ? (int) dlon : (int) (prevLon + dlon);
            int lat = prevT == null ? (int) dlat : (int) (prevLat + dlat);
            if (off[0] + 2 > blob.length) {
                throw new IllegalArgumentException("truncated point tail");
            }
            int spd = blob[off[0]] & 0xFF;
            int packed = blob[off[0] + 1] & 0xFF;
            off[0] += 2;
            BinaryPoint p = new BinaryPoint();
            p.setTMs(t);
            p.setUuid16(uuid);
            p.setLocId(loc);
            p.setLonI(lon);
            p.setLatI(lat);
            p.setSpeed(spd == 255 ? -1 : spd);
            p.setState(packed & 3);
            p.setDirection((packed >> 2) & 3);
            p.setFlags((packed >> 4) & 3);
            out.add(p);
            prevT = t;
            prevLon = lon;
            prevLat = lat;
        }
        if (off[0] != blob.length) {
            throw new IllegalArgumentException("trailing bytes");
        }
        return out;
    }


    // ------------------------------------------------------------------
    // v3 编码 / 解码（8 态：state 3bit | direction 2bit | flags 3bit）
    // ------------------------------------------------------------------

    /** 编码为 v3 字节流：布局与 v2 相同，仅 packed 字节重新分位以容纳 8 态。 */
    public static byte[] encodeV3(List<BinaryPoint> points) {
        if (points == null) {
            points = new ArrayList<BinaryPoint>();
        }
        if (points.size() > 255) {
            throw new IllegalArgumentException("codec v3 单条轨迹点数不能超过 255，实际 " + points.size());
        }
        ByteArrayBuilder out = new ByteArrayBuilder(2 + points.size() * 32);
        out.write(VERSION_V3);
        out.write(points.size());
        Long prevT = null;
        int prevLon = 0;
        int prevLat = 0;
        for (BinaryPoint p : points) {
            byte[] uuid = p.getUuid16();
            if (uuid == null || uuid.length != 16) {
                throw new IllegalArgumentException("point uuid 必须为 16 字节");
            }
            long t = p.getTMs();
            putUVarint(out, zigzag(prevT == null ? t : t - prevT));
            out.write(uuid);
            putUVarint(out, p.getLocId());
            int lon = p.getLonI();
            int lat = p.getLatI();
            putUVarint(out, zigzag(prevT == null ? lon : (long) lon - prevLon));
            putUVarint(out, zigzag(prevT == null ? lat : (long) lat - prevLat));
            int spd = p.getSpeed();
            out.write(spd < 0 ? 255 : Math.min(spd, 254));
            out.write((p.getState() & 7) | ((p.getDirection() & 3) << 3) | ((p.getFlags() & 7) << 5));
            prevT = t;
            prevLon = lon;
            prevLat = lat;
        }
        return out.toByteArray();
    }

    /** 解码 v3 字节流。 */
    public static List<BinaryPoint> decodeV3(byte[] blob) {
        if (blob == null || blob.length < 2 || (blob[0] & 0xFF) != VERSION_V3) {
            throw new IllegalArgumentException("bad trailpoints v3 codec version");
        }
        int n = blob[1] & 0xFF;
        int[] off = new int[]{2};
        List<BinaryPoint> out = new ArrayList<BinaryPoint>(n);
        Long prevT = null;
        int prevLon = 0;
        int prevLat = 0;
        for (int i = 0; i < n; i++) {
            long dt = unzigzag(getUVarint(blob, off));
            long t = prevT == null ? dt : prevT + dt;
            if (off[0] + 16 > blob.length) {
                throw new IllegalArgumentException("truncated uuid");
            }
            byte[] uuid = new byte[16];
            System.arraycopy(blob, off[0], uuid, 0, 16);
            off[0] += 16;
            long loc = getUVarint(blob, off);
            long dlon = unzigzag(getUVarint(blob, off));
            long dlat = unzigzag(getUVarint(blob, off));
            int lon = prevT == null ? (int) dlon : (int) (prevLon + dlon);
            int lat = prevT == null ? (int) dlat : (int) (prevLat + dlat);
            if (off[0] + 2 > blob.length) {
                throw new IllegalArgumentException("truncated point tail");
            }
            int spd = blob[off[0]] & 0xFF;
            int packed = blob[off[0] + 1] & 0xFF;
            off[0] += 2;
            BinaryPoint p = new BinaryPoint();
            p.setTMs(t);
            p.setUuid16(uuid);
            p.setLocId(loc);
            p.setLonI(lon);
            p.setLatI(lat);
            p.setSpeed(spd == 255 ? -1 : spd);
            p.setState(packed & 7);
            p.setDirection((packed >> 3) & 3);
            p.setFlags((packed >> 5) & 7);
            out.add(p);
            prevT = t;
            prevLon = lon;
            prevLat = lat;
        }
        if (off[0] != blob.length) {
            throw new IllegalArgumentException("trailing bytes");
        }
        return out;
    }

    /**
     * 把轨迹点模型编码为 v3（实时链路/批量造数写库用）。
     * flags：bit0=坐标缺失，bit1=pointUuid 非标准 uuid 被 MD5 折叠，bit2=补点（由调用方置位）。
     */
    public static byte[] encodeTrailPointsV3(List<TrailPoint> points, LocationResolver resolver) {
        List<BinaryPoint> out = new ArrayList<BinaryPoint>();
        if (points != null) {
            for (TrailPoint point : points) {
                ResolvedLocation loc = resolver == null ? null : resolver.resolve(point);
                if (loc == null) {
                    continue;
                }
                String pu = point.getPointUuid();
                byte[] uuid = pointUuid16(pu);
                if (uuid == null) {
                    continue;
                }
                boolean folded = parseUuid16(pu) == null;
                int idx = stateIndexV3(point.getStateType());
                boolean coordMissing = false;
                int lonI;
                int latI;
                if (point.getLon() != null && point.getLat() != null) {
                    lonI = scaleCoord(point.getLon());
                    latI = scaleCoord(point.getLat());
                } else if (loc.getLon1e6() != null && loc.getLat1e6() != null) {
                    lonI = loc.getLon1e6();
                    latI = loc.getLat1e6();
                } else {
                    lonI = 0;
                    latI = 0;
                    coordMissing = true;
                }
                int speed = point.getSpeed() == null ? -1 : point.getSpeed();
                int direction = Boolean.TRUE.equals(point.getDirection()) ? 1 : 0;
                int flags = (coordMissing ? 1 : 0) | (folded ? 2 : 0);
                out.add(new BinaryPoint(point.getCaptureTime() == null ? 0L : point.getCaptureTime().toEpochMilli(),
                        uuid, loc.getLocationId(), lonI, latI, speed, idx & 7, direction & 3, flags & 7));
            }
        }
        return encodeV3(out);
    }

    /** stateType → v3 8 态索引（0..7，与 SQL v3 分支 CASE 一致）。 */
    public static int stateIndexV3(StateType type) {
        if (type == null) {
            return 1;
        }
        switch (type) {
            case FEE_RECORD:
                return 0;
            case GANTRY_CAPTURE:
                return 1;
            case STATION_CAPTURE:
                return 2;
            case PROV_CAPTURE:
                return 3;
            case BORDER_WEIGHING:
                return 4;
            case SERVICE_AREA_CAPTURE:
                return 5;
            case FEE_STATION_ENTER:
                return 6;
            case FEE_STATION_EXIT:
                return 7;
            default:
                return 1;
        }
    }

    /** v3 8 态索引 → StateType。 */
    public static StateType stateTypeOfV3(int idx) {
        switch (idx) {
            case 0:
                return StateType.FEE_RECORD;
            case 1:
                return StateType.GANTRY_CAPTURE;
            case 2:
                return StateType.STATION_CAPTURE;
            case 3:
                return StateType.PROV_CAPTURE;
            case 4:
                return StateType.BORDER_WEIGHING;
            case 5:
                return StateType.SERVICE_AREA_CAPTURE;
            case 6:
                return StateType.FEE_STATION_ENTER;
            case 7:
                return StateType.FEE_STATION_EXIT;
            default:
                return StateType.GANTRY_CAPTURE;
        }
    }

    // ------------------------------------------------------------------
    // v1 编码 / 解码（兼容旧行）
    // ------------------------------------------------------------------

    public static byte[] encodeV1(List<BinaryPoint> points) {
        if (points == null) {
            points = new ArrayList<BinaryPoint>();
        }
        if (points.size() > 255) {
            throw new IllegalArgumentException("codec v1 单条轨迹点数不能超过 255");
        }
        ByteBuffer buf = ByteBuffer.allocate(2 + points.size() * V1_POINT_SIZE).order(ByteOrder.BIG_ENDIAN);
        buf.put((byte) VERSION_V1);
        buf.put((byte) points.size());
        for (BinaryPoint p : points) {
            buf.putLong(p.getTMs());
            buf.put(p.getUuid16());
            buf.putInt((int) p.getLocId());
            buf.putInt(p.getLonI());
            buf.putInt(p.getLatI());
            buf.putShort((short) p.getSpeed());
            buf.put((byte) p.getState());
            buf.put((byte) p.getDirection());
            buf.put((byte) p.getFlags());
        }
        return buf.array();
    }

    public static List<BinaryPoint> decodeV1(byte[] blob) {
        if (blob == null || blob.length < 2 || (blob[0] & 0xFF) != VERSION_V1) {
            throw new IllegalArgumentException("bad trailpoints codec version");
        }
        int n = blob[1] & 0xFF;
        if (blob.length != 2 + n * V1_POINT_SIZE) {
            throw new IllegalArgumentException("bad trailpoints v1 length");
        }
        ByteBuffer buf = ByteBuffer.wrap(blob, 2, blob.length - 2).order(ByteOrder.BIG_ENDIAN);
        List<BinaryPoint> out = new ArrayList<BinaryPoint>(n);
        for (int i = 0; i < n; i++) {
            long t = buf.getLong();
            byte[] uuid = new byte[16];
            buf.get(uuid);
            int loc = buf.getInt();
            int lon = buf.getInt();
            int lat = buf.getInt();
            int speed = buf.getShort();
            int state = buf.get() & 0xFF;
            int direction = buf.get() & 0xFF;
            int flags = buf.get() & 0xFF;
            out.add(new BinaryPoint(t, uuid, loc, lon, lat, speed, state, direction, flags));
        }
        return out;
    }

    /** 版本协商解码：按首字节自动识别 v1 / v2。 */
    public static List<BinaryPoint> decodeAny(byte[] blob) {
        if (blob == null || blob.length == 0) {
            return new ArrayList<BinaryPoint>();
        }
        int version = blob[0] & 0xFF;
        if (version == VERSION_V1) {
            return decodeV1(blob);
        }
        if (version == VERSION_V2) {
            return decodeV2(blob);
        }
        if (version == VERSION_V3) {
            return decodeV3(blob);
        }
        throw new IllegalArgumentException("unsupported trailpoints codec version: " + version);
    }

    // ------------------------------------------------------------------
    // TrailPoint -> v2 字节流（实时链路写库用）
    // ------------------------------------------------------------------

    /**
     * 把 JSON 轨迹点模型转换为 v2 字节流。
     *
     * @param points   轨迹点（按时间有序）
     * @param resolver 位置解析器；返回 null 的点按迁移脚本口径跳过
     * @return v2 字节流（无有效点时为 b"\x02\x00"）
     */
    public static byte[] encodeTrailPointsV2(List<TrailPoint> points, LocationResolver resolver) {
        List<BinaryPoint> out = new ArrayList<BinaryPoint>();
        if (points != null) {
            for (TrailPoint point : points) {
                ResolvedLocation loc = resolver == null ? null : resolver.resolve(point);
                if (loc == null) {
                    continue;
                }
                byte[] uuid = pointUuid16(point.getPointUuid());
                if (uuid == null) {
                    continue;
                }
                int idx = stateIndex(point.getStateType());
                boolean coordMissing = false;
                int lonI;
                int latI;
                if (point.getLon() != null && point.getLat() != null) {
                    lonI = scaleCoord(point.getLon());
                    latI = scaleCoord(point.getLat());
                } else if (loc.getLon1e6() != null && loc.getLat1e6() != null) {
                    lonI = loc.getLon1e6();
                    latI = loc.getLat1e6();
                } else {
                    lonI = 0;
                    latI = 0;
                    coordMissing = true;
                }
                int speed = point.getSpeed() == null ? -1 : point.getSpeed();
                int direction = Boolean.TRUE.equals(point.getDirection()) ? 1 : 0;
                int flags = ((idx >> 2) & 1) | (coordMissing ? 2 : 0);
                out.add(new BinaryPoint(point.getCaptureTime() == null ? 0L : point.getCaptureTime().toEpochMilli(),
                        uuid, loc.getLocationId(), lonI, latI, speed, idx & 3, direction & 3, flags));
            }
        }
        return encodeV2(out);
    }

    /** stateType → v2 2 位 state + 扩展位（与 migrate_opt2.STATE_TYPE_INDEX 一致）。 */
    public static int stateIndex(StateType type) {
        if (type == null) {
            return 1;
        }
        switch (type) {
            case FEE_RECORD:
                return 0;
            case GANTRY_CAPTURE:
                return 1;
            case STATION_CAPTURE:
                return 2;
            case PROV_CAPTURE:
                return 3;
            case BORDER_WEIGHING:
                return 4;
            case SERVICE_AREA_CAPTURE:
                return 5;
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
            default:
                // 出入口流水点按卡口/计费点兜底，与 SQL 解码 else 分支一致
                return 1;
        }
    }

    /** 解析 32 位 hex（可带 UUID 连字符）为 16 字节。 */
    public static byte[] parseUuid16(String value) {
        if (value == null) {
            return null;
        }
        // 快路径：标准 36 字符 UUID（8-4-4-4-12），免 replace("-") 与 trim() 的两次 String 分配
        if (value.length() == 36 && value.charAt(8) == '-' && value.charAt(13) == '-'
                && value.charAt(18) == '-' && value.charAt(23) == '-') {
            byte[] out = new byte[16];
            int p = 0;
            for (int i = 0; i < 36; i++) {
                char c = value.charAt(i);
                if (c == '-') continue;
                int hi = Character.digit(c, 16);
                int lo = Character.digit(value.charAt(++i), 16);
                if (hi < 0 || lo < 0) return null;
                out[p++] = (byte) ((hi << 4) | lo);
            }
            return p == 16 ? out : null;
        }
        String hex = value.replace("-", "").trim();
        if (hex.length() != 32) {
            return null;
        }
        byte[] out = new byte[16];
        for (int i = 0; i < 16; i++) {
            int hi = Character.digit(hex.charAt(i * 2), 16);
            int lo = Character.digit(hex.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) {
                return null;
            }
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    /**
     * 轨迹点唯一键 → 16 字节：合法 32 位 hex（含连字符 UUID）原样解析，与离线迁移逐字节一致；
     * 非 UUID 形态的业务主键（如收费流水 big_id、入口站 id=E12345）用确定性 MD5 折叠，
     * 避免实时链路因 codec v2 固定 16 字节而静默丢点。
     */
    public static byte[] pointUuid16(String value) {
        byte[] direct = parseUuid16(value);
        if (direct != null) {
            return direct;
        }
        if (value == null || value.trim().isEmpty()) {
            return null;
        }
        java.util.UUID folded = java.util.UUID.nameUUIDFromBytes(
                value.getBytes(java.nio.charset.StandardCharsets.UTF_8));
        byte[] out = new byte[16];
        long hi = folded.getMostSignificantBits();
        long lo = folded.getLeastSignificantBits();
        for (int i = 0; i < 8; i++) {
            out[i] = (byte) (hi >>> (56 - 8 * i));
            out[8 + i] = (byte) (lo >>> (56 - 8 * i));
        }
        return out;
    }

    /** 解析 32 位 hex（可带 UUID 连字符）为字节；非法返回 null。 */
    public static byte[] parseHexBytes(String value) {
        return parseUuid16(value);
    }

    /**
     * 经纬度 ×1e6 四舍五入（HALF_UP），与旧 BigDecimal.valueOf(v).setScale(6, HALF_UP) 等价。
     * 2 亿行 × 约 10 点 × 2 坐标 = 40 亿次调用：BigDecimal 版本每秒仅能处理约 150 万次，
     * 且与 encodeTrailPointsV2 共同构成造数客户端 CPU 主热点；纯算术版本快一个数量级且零分配。
     */
    static int scaleCoord(double value) {
        double scaled = value * 1_000_000.0;
        double frac = Math.abs(scaled - Math.rint(scaled));
        // 远离 .5 边界的绝大多数坐标走零分配纯算术；精确半值受 IEEE754 乘法误差影响，
        // 回退 BigDecimal 保证与旧实现逐字节等价（HALF_UP 负数远离零）。
        if (Math.abs(frac - 0.5) > 1e-6) {
            return (int) Math.rint(scaled);
        }
        return scaleCoordReference(value);
    }

    /** 保留旧实现仅用于等价性测试。 */
    static int scaleCoordReference(double value) {
        return BigDecimal.valueOf(value).setScale(6, RoundingMode.HALF_UP)
                .movePointRight(6).intValueExact();
    }

    private static long zigzag(long v) {
        return v >= 0 ? (v << 1) : ((-v) << 1) - 1;
    }

    private static long unzigzag(long u) {
        return (u & 1) == 0 ? (u >> 1) : -((u + 1) >> 1);
    }

    private static void putUVarint(ByteArrayBuilder out, long value) {
        if (value < 0) {
            throw new IllegalArgumentException("uvarint negative");
        }
        while (true) {
            int b = (int) (value & 0x7F);
            value >>>= 7;
            if (value != 0) {
                out.write(b | 0x80);
            } else {
                out.write(b);
                return;
            }
        }
    }

    private static long getUVarint(byte[] blob, int[] off) {
        int shift = 0;
        long val = 0;
        while (true) {
            if (off[0] >= blob.length) {
                throw new IllegalArgumentException("truncated varint");
            }
            int b = blob[off[0]++] & 0xFF;
            val |= ((long) (b & 0x7F)) << shift;
            if ((b & 0x80) == 0) {
                return val;
            }
            shift += 7;
            if (shift > 63) {
                throw new IllegalArgumentException("varint too long");
            }
        }
    }

    /** 轻量可变长字节缓冲（避免每点分配 ByteArrayOutputStream 同步开销）。 */
    private static final class ByteArrayBuilder {
        private byte[] buf;
        private int size;

        ByteArrayBuilder(int capacity) {
            this.buf = new byte[Math.max(16, capacity)];
        }

        void write(int b) {
            ensure(1);
            buf[size++] = (byte) b;
        }

        void write(byte[] bytes) {
            ensure(bytes.length);
            System.arraycopy(bytes, 0, buf, size, bytes.length);
            size += bytes.length;
        }

        private void ensure(int extra) {
            if (size + extra > buf.length) {
                int next = Math.max(buf.length * 2, size + extra);
                byte[] copy = new byte[next];
                System.arraycopy(buf, 0, copy, 0, size);
                buf = copy;
            }
        }

        byte[] toByteArray() {
            byte[] out = new byte[size];
            System.arraycopy(buf, 0, out, 0, size);
            return out;
        }
    }
}
