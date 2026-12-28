/*
 * @description 车辆画像。流水数据的真实性很大程度取决于车辆属性是否自洽：
 *              货车轴数多、称重大、限速低；新能源车牌为绿色 8 位；车牌颜色码与车牌类型必须匹配。
 *              本类按中国高速实际车型分布抽样生成，供所有流水类型共用，避免同一辆车在不同表里车型打架。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import java.io.Serializable;
import java.util.Random;

/**
 * 车辆画像（车牌、车型、轴数、载重、速度系数）。
 */
public class VehicleProfile implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 车型大类。 */
    public enum Category {
        CAR, SUV, BUS, LIGHT_TRUCK, HEAVY_TRUCK
    }

    private static final String[] PROVINCES = {"赣", "赣", "赣", "赣", "粤", "湘", "鄂", "皖", "浙", "闽", "苏"};

    private String plateNumber;
    private String plateCore;
    private String plateColor;
    private int plateColorCode;
    private String plateType;
    private int plateTypeCode;
    private Category category;
    private int vehicleClass;
    private int vehicleTypeCode;
    private String vehicleTypeName;
    private int axleCount;
    private int weightKg;
    private int limitWeightKg;
    private int lengthMm;
    private int heightMm;
    private String brand;
    private String color;
    private int colorCode;
    private double preferredSpeedKmh;
    /**
     * 车牌派生字段缓存。这些值只与车牌有关，却在每种流水里各算一次：
     * 旧实现每行一次 String.format / hashCode，2000 万门架流水就是数千万次格式化。
     */
    private String macAddress;
    private String obuId;
    private String obuSn;
    private String terminalNo;
    private String tac;

    /**
     * OBU 序列号池（来自 dim_obu.obu_sn）。opt2 的 obu_id 是外键，mapper 用 obusn 反查
     * dim_obu；造数若用随机十进制串，100% 查不到 → obu_id 全 NULL。
     */
    private static volatile java.util.List<String> OBU_SN_POOL =
            java.util.Collections.emptyList();

    public static void setObuSnPool(java.util.List<String> pool) {
        OBU_SN_POOL = pool == null ? java.util.Collections.<String>emptyList()
                : java.util.Collections.unmodifiableList(new java.util.ArrayList<String>(pool));
    }

    /**
     * 按真实车型分布抽样：小客车 62%、SUV 18%、客车 5%、轻型货车 8%、重型货车 7%。
     */
    public static VehicleProfile random(Random random) {
        VehicleProfile v = new VehicleProfile();
        double r = random.nextDouble();
        if (r < 0.62D) {
            v.category = Category.CAR;
        } else if (r < 0.80D) {
            v.category = Category.SUV;
        } else if (r < 0.85D) {
            v.category = Category.BUS;
        } else if (r < 0.93D) {
            v.category = Category.LIGHT_TRUCK;
        } else {
            v.category = Category.HEAVY_TRUCK;
        }
        v.plateCore = randomPlate(random);
        v.plateNumber = v.plateCore;
        v.applyCategory(random);
        return v;
    }

    private void applyCategory(Random random) {
        switch (category) {
            case CAR:
                plateColor = "蓝色";
                plateColorCode = 1;
                plateType = "普通蓝牌";
                plateTypeCode = 4;
                vehicleClass = 1;
                vehicleTypeCode = 9;
                vehicleTypeName = "轿车";
                axleCount = 2;
                weightKg = 1400 + random.nextInt(600);
                limitWeightKg = 4500;
                lengthMm = 4600 + random.nextInt(400);
                heightMm = 1450 + random.nextInt(200);
                preferredSpeedKmh = 105 + random.nextInt(15);
                break;
            case SUV:
                plateColor = "蓝色";
                plateColorCode = 1;
                plateType = "普通蓝牌";
                plateTypeCode = 4;
                vehicleClass = 1;
                vehicleTypeCode = 11;
                vehicleTypeName = "越野车";
                axleCount = 2;
                weightKg = 1800 + random.nextInt(700);
                limitWeightKg = 4500;
                lengthMm = 4700 + random.nextInt(300);
                heightMm = 1650 + random.nextInt(200);
                preferredSpeedKmh = 100 + random.nextInt(18);
                break;
            case BUS:
                plateColor = "黄色";
                plateColorCode = 2;
                plateType = "大型汽车";
                plateTypeCode = 1;
                vehicleClass = 3;
                vehicleTypeCode = 20;
                vehicleTypeName = "大型客车";
                axleCount = 2 + random.nextInt(2);
                weightKg = 12000 + random.nextInt(5000);
                limitWeightKg = 18000;
                lengthMm = 11000 + random.nextInt(1500);
                heightMm = 3400 + random.nextInt(300);
                preferredSpeedKmh = 85 + random.nextInt(12);
                break;
            case LIGHT_TRUCK:
                plateColor = "蓝色";
                plateColorCode = 1;
                plateType = "小型货车";
                plateTypeCode = 5;
                vehicleClass = 2;
                vehicleTypeCode = 30;
                vehicleTypeName = "轻型货车";
                axleCount = 2;
                weightKg = 3500 + random.nextInt(2500);
                limitWeightKg = 4500;
                lengthMm = 6000 + random.nextInt(1500);
                heightMm = 2400 + random.nextInt(500);
                preferredSpeedKmh = 80 + random.nextInt(12);
                break;
            default:
                plateColor = "黄色";
                plateColorCode = 2;
                plateType = "大型汽车";
                plateTypeCode = 1;
                vehicleClass = 4;
                vehicleTypeCode = 31;
                vehicleTypeName = "重型货车";
                axleCount = 4 + random.nextInt(3);
                weightKg = 18000 + random.nextInt(30000);
                limitWeightKg = 49000;
                lengthMm = 12000 + random.nextInt(5000);
                heightMm = 3600 + random.nextInt(600);
                preferredSpeedKmh = 70 + random.nextInt(12);
                break;
        }
        String[] brands = {"大众", "丰田", "本田", "比亚迪", "解放", "东风", "宇通", "金龙", "其他"};
        String[] colors = {"白色", "黑色", "银色", "灰色", "红色", "蓝色"};
        brand = brands[random.nextInt(brands.length)];
        color = colors[random.nextInt(colors.length)];
        colorCode = 10 + random.nextInt(8);
        // 车牌派生字段延迟到首次使用时计算：门架流水只用得到车牌/车型，
        // 若在 20 万车辆池构造时为每辆车格式化 MAC，会白白增加启动开销。
    }

    /**
     * 预计算车牌派生字段（MAC/OBU/终端号/TAC）。
     *
     * <p>原实现散落在 {@code EventFactory} 每行调用 {@code String.format} 与 {@code hashCode}，
     * 与车牌一一对应的值重复计算了数亿次。这里在车辆画像构造时算一次。</p>
     */
    private void derivePlateFields() {
        int hash = plateCore == null ? 0 : (plateCore.hashCode() & 0x7FFFFFFF);
        macAddress = String.format("02:%02X:%02X:%02X:%02X:%02X",
                (hash >> 24) & 0xFF, (hash >> 16) & 0xFF, (hash >> 8) & 0xFF,
                hash & 0xFF, (hash * 31) & 0xFF);
        obuId = "OBU" + hash;
        java.util.List<String> obuPool = OBU_SN_POOL;
        if (obuPool.isEmpty()) {
            obuSn = String.valueOf(hash);
        } else {
            obuSn = obuPool.get(hash % obuPool.size());
        }
        // terminalno/terminaltransno 在 opt2 里按 12/8 位十六进制串解析（legacy 样本
        // "21360002B672"），旧值 "T12345" 含非 hex 字符 → terminal_no 全 NULL。
        terminalNo = String.format("2136%08X", hash);
        tac = String.format("%08X", hash ^ 0x5A5A5A5A);
    }

    /** 生成符合省级简称 + 发牌机关字母 + 5 位序号规则的车牌，新能源车偶发 6 位序号。 */
    private static String randomPlate(Random random) {
        String province = PROVINCES[random.nextInt(PROVINCES.length)];
        char city = (char) ('A' + random.nextInt(11));
        String alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ0123456789";
        boolean newEnergy = random.nextDouble() < 0.08D;
        int length = newEnergy ? 6 : 5;
        StringBuilder sb = new StringBuilder();
        sb.append(province).append(city);
        for (int i = 0; i < length; i++) {
            sb.append(alphabet.charAt(random.nextInt(alphabet.length())));
        }
        return sb.toString();
    }

    /** 车货总重（kg），用于称重与出口重量。 */
    public int totalWeightKg() {
        return weightKg;
    }

    public String getPlateNumber() {
        return plateNumber;
    }

    public void setPlateNumber(String plateNumber) {
        this.plateNumber = plateNumber;
    }

    public String getPlateCore() {
        return plateCore;
    }

    public void setPlateCore(String plateCore) {
        this.plateCore = plateCore;
    }

    public String getPlateColor() {
        return plateColor;
    }

    public void setPlateColor(String plateColor) {
        this.plateColor = plateColor;
    }

    public int getPlateColorCode() {
        return plateColorCode;
    }

    public void setPlateColorCode(int plateColorCode) {
        this.plateColorCode = plateColorCode;
    }

    public String getPlateType() {
        return plateType;
    }

    public void setPlateType(String plateType) {
        this.plateType = plateType;
    }

    public int getPlateTypeCode() {
        return plateTypeCode;
    }

    public void setPlateTypeCode(int plateTypeCode) {
        this.plateTypeCode = plateTypeCode;
    }

    public Category getCategory() {
        return category;
    }

    public void setCategory(Category category) {
        this.category = category;
    }

    public int getVehicleClass() {
        return vehicleClass;
    }

    public void setVehicleClass(int vehicleClass) {
        this.vehicleClass = vehicleClass;
    }

    public int getVehicleTypeCode() {
        return vehicleTypeCode;
    }

    public void setVehicleTypeCode(int vehicleTypeCode) {
        this.vehicleTypeCode = vehicleTypeCode;
    }

    public String getVehicleTypeName() {
        return vehicleTypeName;
    }

    public void setVehicleTypeName(String vehicleTypeName) {
        this.vehicleTypeName = vehicleTypeName;
    }

    public int getAxleCount() {
        return axleCount;
    }

    public void setAxleCount(int axleCount) {
        this.axleCount = axleCount;
    }

    public int getWeightKg() {
        return weightKg;
    }

    public void setWeightKg(int weightKg) {
        this.weightKg = weightKg;
    }

    public int getLimitWeightKg() {
        return limitWeightKg;
    }

    public void setLimitWeightKg(int limitWeightKg) {
        this.limitWeightKg = limitWeightKg;
    }

    public int getLengthMm() {
        return lengthMm;
    }

    public void setLengthMm(int lengthMm) {
        this.lengthMm = lengthMm;
    }

    public int getHeightMm() {
        return heightMm;
    }

    public void setHeightMm(int heightMm) {
        this.heightMm = heightMm;
    }

    public String getBrand() {
        return brand;
    }

    public void setBrand(String brand) {
        this.brand = brand;
    }

    public String getColor() {
        return color;
    }

    public void setColor(String color) {
        this.color = color;
    }

    public int getColorCode() {
        return colorCode;
    }

    public void setColorCode(int colorCode) {
        this.colorCode = colorCode;
    }

    public double getPreferredSpeedKmh() {
        return preferredSpeedKmh;
    }

    public void setPreferredSpeedKmh(double preferredSpeedKmh) {
        this.preferredSpeedKmh = preferredSpeedKmh;
    }

    public String getMacAddress() {
        if (macAddress == null) {
            derivePlateFields();
        }
        return macAddress;
    }

    public String getObuId() {
        if (obuId == null) {
            derivePlateFields();
        }
        return obuId;
    }

    public String getObuSn() {
        if (obuSn == null) {
            derivePlateFields();
        }
        return obuSn;
    }

    public String getTerminalNo() {
        if (terminalNo == null) {
            derivePlateFields();
        }
        return terminalNo;
    }

    public String getTac() {
        if (tac == null) {
            derivePlateFields();
        }
        return tac;
    }
}
