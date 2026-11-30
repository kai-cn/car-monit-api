package com.ruoyi.simulator.generator;

import java.io.Serializable;

/**
 * 车辆画像：车牌颜色、车型、车种、轴数、重量。
 */
public class VehicleProfile implements Serializable {

    private static final long serialVersionUID = 1L;

    private final String plate;
    private final int plateColorCode;
    private final String plateColor;
    private final int vehicleClass;
    private final int vehicleType;
    private final int axleCount;
    private final int weight;
    private final double speedFactor;

    public VehicleProfile(String plate, int plateColorCode, String plateColor, int vehicleClass,
                          int vehicleType, int axleCount, int weight, double speedFactor) {
        this.plate = plate;
        this.plateColorCode = plateColorCode;
        this.plateColor = plateColor;
        this.vehicleClass = vehicleClass;
        this.vehicleType = vehicleType;
        this.axleCount = axleCount;
        this.weight = weight;
        this.speedFactor = speedFactor;
    }

    public String getPlate() {
        return plate;
    }

    public int getPlateColorCode() {
        return plateColorCode;
    }

    public String getPlateColor() {
        return plateColor;
    }

    public int getVehicleClass() {
        return vehicleClass;
    }

    public int getVehicleType() {
        return vehicleType;
    }

    public int getAxleCount() {
        return axleCount;
    }

    public int getWeight() {
        return weight;
    }

    public double getSpeedFactor() {
        return speedFactor;
    }
}
