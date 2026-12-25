package com.ruoyi.base.domain;

import java.util.Date;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableId;
import com.fasterxml.jackson.annotation.JsonFormat;
import com.baomidou.mybatisplus.annotation.TableName;
import tools.jackson.databind.ser.std.ToStringSerializer;
import tools.jackson.databind.annotation.JsonSerialize;
import lombok.Data;
import lombok.EqualsAndHashCode;
import lombok.experimental.Accessors;
import com.ruoyi.common.annotation.Excel;
import com.ruoyi.common.core.domain.BasePlusEntity;
import com.ruoyi.common.core.domain.Custom;

/**
 * 省界称重对象 ods_szdn_province_border_vehicle_weight_newstructure
 *
 * @author ruoyi
 * @date 2025-09-18
 */
@Data
@TableName("ods_szdn_province_border_vehicle_weight_newstructure")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsSzdnProvinceBorderVehicleWeightNewstructure implements Custom {

    /** 雪花主键（64 位 bigint，JSON 输出字符串防前端精度丢失） */
    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;


    /**
     * 数据来源
     */
    @Excel(name = "数据来源")
    @TableField(exist = false)
    private String dataSource;

    /**
     * 数据类型
     */
    @Excel(name = "数据类型")
    @TableField(exist = false)
    private String dataType;

    /**
     * 车牌号
     */
    @Excel(name = "车牌号")
    @TableField("plate")
    private String plateNo;

    /**
     * 站点ID
     */
    @Excel(name = "站点ID")
    @TableField(exist = false)
    private String siteId;

    /**
     * 设备地点
     */
    @Excel(name = "设备地点")
    @TableField(exist = false)
    private String location;

    /**
     * 车道号
     */
    @Excel(name = "车道号")
    @TableField("lane_no")
    private Long driveNo;

    /**
     * 车牌颜色索引
     */
    @Excel(name = "车牌颜色索引")
    @TableField(exist = false)
    private String plateColor;

    /**
     * 车牌颜色代码
     */
    @Excel(name = "车牌颜色代码")
    @TableField(exist = false)
    private String plateColorCode;

    /**
     * 车牌类型索引
     */
    @Excel(name = "车牌类型索引")
    @TableField(exist = false)
    private String plateType;

    /**
     * 车牌类型代码
     */
    @Excel(name = "车牌类型代码")
    @TableField(exist = false)
    private String plateTypeCode;

    /**
     * 车辆颜色代号
     */
    @Excel(name = "车辆颜色代号")
    @TableField(exist = false)
    private String vehicleColor;

    /**
     * 车辆颜色代码
     */
    @Excel(name = "车辆颜色代码")
    @TableField(exist = false)
    private String vehicleColorCode;

    /**
     * 车辆类型代号
     */
    @Excel(name = "车辆类型代号")
    @TableField(exist = false)
    private String vehicleType;

    /**
     * 车辆类型代码
     */
    @Excel(name = "车辆类型代码")
    @TableField(exist = false)
    private String vehicleTypeCode;

    /**
     * 车辆速度（km/h）
     */
    @Excel(name = "车辆速度", readConverterExp = "k=m/h")
    @TableField("vehicle_speed")
    private Long vehicleSpeed;

    /**
     * 是否超载
     */
    @Excel(name = "是否超载")
    @TableField(exist = false)
    private Long isOverweight;

    /**
     * 轴数
     */
    @Excel(name = "轴数")
    @TableField("axle_num")
    private Long axleNum;

    /**
     * 超重量（KG）
     */
    @Excel(name = "超重量", readConverterExp = "K=G")
    @TableField("over_weight")
    private Long overWeight;

    /**
     * 重量（KG）
     */
    @Excel(name = "重量", readConverterExp = "K=G")
    @TableField("vehicle_weight")
    private Long vehicleWeight;

    /**
     * 车辆限重（KG）
     */
    @Excel(name = "车辆限重", readConverterExp = "K=G")
    @TableField("limit_weight")
    private Long limitWeight;

    /**
     * 检测时间Unix格式
     */
    @Excel(name = "检测时间Unix格式")
    @TableField(exist = false)
    private Long checkTimeUnix;

    /**
     * 检测时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "检测时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("check_time")
    private Date checkTime;

    /**
     * 轴型
     */
    @Excel(name = "轴型")
    @TableField("axle_model")
    private Long axleModel;

    /**
     * 超载率
     */
    @Excel(name = "超载率")
    @TableField("load_rate")
    private Long loadRate;

    /**
     * 轴型详细数据
     */
    @Excel(name = "轴型详细数据")
    @TableField(exist = false)
    private String axleArray;

    /**
     * 图片数组
     */
    @Excel(name = "图片数组")
    @TableField(exist = false)
    private String weighingImagesArry;

    /**
     * 加载时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "加载时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("load_time")
    private Date loadTime;

    /**
     * 分类分级
     */
    @Excel(name = "分类分级")
    @TableField("grade_level")
    private Long gradeLevel;

    /**
     * datauuid
     */
    @Excel(name = "datauuid")
    @TableField(exist = false)
    private String datauuid;

    @TableField(exist = false)
    private String reserve1;

    @TableField(exist = false)
    private String reserve2;

    @TableField(exist = false)
    private String reserve3;

    @TableField(exist = false)
    private String queryUuids;


}
