package com.ruoyi.base.domain;

import java.util.Date;
import com.fasterxml.jackson.annotation.JsonFormat;
import com.baomidou.mybatisplus.annotation.TableName;
import tools.jackson.databind.ser.std.ToStringSerializer;
import tools.jackson.databind.annotation.JsonSerialize;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.IdType;
import lombok.Data;
import lombok.EqualsAndHashCode;
import lombok.experimental.Accessors;
import com.ruoyi.common.annotation.Excel;
import com.ruoyi.common.core.domain.BasePlusEntity;
import com.ruoyi.common.core.domain.Custom;

/**
 * 车辆出入口拟合轨迹对象 zdata_trail_fitting
 *
 * @author ruoyi
 * @date 2025-10-15
 */
@Data
@TableName("zdata_trail_fitting")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class ZdataTrailFitting  implements Custom {

    /** 雪花主键（64 位 bigint，JSON 输出字符串防前端精度丢失） */
    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;


    /** 轨迹唯一标识（cid） */
    @TableField(exist = false)
    private String cid;

    /** 入口车轴数 */
    @Excel(name = "入口车轴数")
    @TableField("en_axle_count")
    private Integer enaxlecount;

    /** 入口时间 */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "入口时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("entime")
    private Date entime;

    /** 入口车道编号 */
    @Excel(name = "入口车道编号")
    @TableField(exist = false)
    private String entolllaneid;

    /** 入口收费站编号 */
    @Excel(name = "入口收费站编号")
    @TableField(exist = false)
    private String entollstationid;

    /** 入口收费站名称 */
    @Excel(name = "入口收费站名称")
    @TableField(exist = false)
    private String entollstationname;

    /** 入口车型分类（收费车型） */
    @Excel(name = "入口车型分类", readConverterExp = "收=费车型")
    @TableField("en_vehicle_class")
    private Integer envehicleclass;

    /** 入口车辆编号 */
    @Excel(name = "入口车辆编号")
    @TableField("plate")
    private String envehicleid;

    /** 入口车辆类型代码 */
    @Excel(name = "入口车辆类型代码")
    @TableField("en_vehicle_type")
    private Integer envehicletype;

    /** 入口称重（kg） */
    @Excel(name = "入口称重", readConverterExp = "k=g")
    @TableField("en_weight")
    private Long enweight;

    /** 出口时间（分区键） */
    @Excel(name = "出口时间", readConverterExp = "分=区键")
    @TableField("extime")
    private Date extime;

    /** 出口车道编号 */
    @Excel(name = "出口车道编号")
    @TableField(exist = false)
    private String extolllaneid;

    /** 出口收费站编号 */
    @Excel(name = "出口收费站编号")
    @TableField(exist = false)
    private String extollstationid;

    /** 出口收费站名称 */
    @Excel(name = "出口收费站名称")
    @TableField(exist = false)
    private String extollstationname;

    /** 出口车型分类（收费车型） */
    @Excel(name = "出口车型分类", readConverterExp = "收=费车型")
    @TableField("ex_vehicle_class")
    private Integer exvehicleclass;

    /** 出口车辆编号 */
    @Excel(name = "出口车辆编号")
    @TableField(exist = false)
    private String exvehicleid;

    /** 出口车辆类型代码 */
    @Excel(name = "出口车辆类型代码")
    @TableField("ex_vehicle_type")
    private Integer exvehicletype;

    /** 出口称重（kg） */
    @Excel(name = "出口称重", readConverterExp = "k=g")
    @TableField("ex_weight")
    private Long exweight;

    /** 拟合轨迹点集合 */
    @Excel(name = "拟合轨迹点集合")
    @TableField(exist = false)
    private String trailpoints;



    /** 查询扩展时间（非物理列） */
    @TableField(exist = false)
    private String startTime;

    /** 查询扩展时间（非物理列） */
    @TableField(exist = false)
    private String endTime;
}
