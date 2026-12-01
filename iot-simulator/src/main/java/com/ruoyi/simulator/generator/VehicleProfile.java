package com.ruoyi.simulator.generator;

/** 车辆画像，用于生成入口称重与车型字段。 */
public class VehicleProfile {

    private String plate;
    private String vehicleType;
    private String vehicleClass;
    private int axleCount;
    private double weight;

    public VehicleProfile() {
    }

    public VehicleProfile(String plate, String vehicleType, String vehicleClass,
                          int axleCount, double weight) {
        this.plate = plate;
        this.vehicleType = vehicleType;
        this.vehicleClass = vehicleClass;
        this.axleCount = axleCount;
        this.weight = weight;
    }

    public String getPlate() {
        return plate;
    }

    public void setPlate(String plate) {
        this.plate = plate;
    }

    public String getVehicleType() {
        return vehicleType;
    }

    public void setVehicleType(String vehicleType) {
        this.vehicleType = vehicleType;
    }

    public String getVehicleClass() {
        return vehicleClass;
    }

    public void setVehicleClass(String vehicleClass) {
        this.vehicleClass = vehicleClass;
    }

    public int getAxleCount() {
        return axleCount;
    }

    public void setAxleCount(int axleCount) {
        this.axleCount = axleCount;
    }

    public double getWeight() {
        return weight;
    }

    public void setWeight(double weight) {
        this.weight = weight;
    }
}
