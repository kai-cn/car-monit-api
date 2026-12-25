package com.ruoyi.base.domain;

import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableName;
import tools.jackson.databind.ser.std.ToStringSerializer;
import tools.jackson.databind.annotation.JsonSerialize;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.IdType;
import com.ruoyi.common.annotation.Excel;
import com.ruoyi.common.core.domain.Custom;
import lombok.Data;
import lombok.EqualsAndHashCode;
import lombok.experimental.Accessors;

import java.util.Date;
import java.util.List;

/**
 * 服务区车辆流水对象 ods_cxzt_fwqclls
 *
 * @author ruoyi
 * @date 2025-10-20
 */
@Data
@TableName("ods_cxzt_fwqclls")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsCxztFwqclls implements Custom {

    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    @TableField(exist = false)
    private String datauuid;

    /** 抓拍照片url */
    @Excel(name = "抓拍照片url")
    @TableField(exist = false)
    private String targetpicurl;

    /** 车辆品牌 */
    @Excel(name = "车辆品牌")
    @TableField(exist = false)
    private String vehiclebrand;

    /** 车牌照片 */
    @Excel(name = "车牌照片")
    @TableField(exist = false)
    private String platepicurl;

    /** 车类型 */
    @Excel(name = "车类型")
    @TableField(exist = false)
    private String rollvehiclestype;

    /** 车牌 */
    @Excel(name = "车牌")
    @TableField("plate")
    private String plateno;

    /** 方向名称 */
    @Excel(name = "方向名称")
    @TableField(exist = false)
    private String directionname;

    /** 车牌类型 */
    @Excel(name = "车牌类型")
    @TableField(exist = false)
    private String platetype;

    /** 是否危化品车 */
    @Excel(name = "是否危化品车")
    @TableField(exist = false)
    private String dangmark;

    /** 通过时间（分区字段） */
    @Excel(name = "通过时间", readConverterExp = "分=区字段")
    @TableField("crosstime")
    private Date crosstime;

    /** 坐标 */
    @Excel(name = "坐标")
    @TableField(exist = false)
    private String axles;

    /** 设备名称 */
    @Excel(name = "设备名称")
    @TableField(exist = false)
    private String devicename;

    /** IP地址 */
    @Excel(name = "IP地址")
    @TableField(exist = false)
    private String ipaddress;

    /** 服务区名称 */
    @Excel(name = "服务区名称")
    @TableField(exist = false)
    private String servicename;

    /** 车辆类型 */
    @Excel(name = "车辆类型")
    @TableField(exist = false)
    private String vehicletype;

    /** 加载时间 */
    @Excel(name = "加载时间")
    @TableField(exist = false)
    private String loadTime;

    /** 分类分级 */
    @Excel(name = "分类分级")
    @TableField(exist = false)
    private String gradeLevel;

    @TableField(exist = false)
    private List<String> uuidList;


}
