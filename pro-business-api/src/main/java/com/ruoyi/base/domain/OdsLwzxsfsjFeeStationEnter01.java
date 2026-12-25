package com.ruoyi.base.domain;

import java.math.BigDecimal;
import java.util.Date;
import java.util.List;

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
 * 收费站入口数据对象 ods_lwzxsfsj_fee_station_enter_01
 *
 * @author ruoyi
 * @date 2025-09-18
 */
@Data
@TableName("ods_lwzxsfsj_fee_station_enter_01")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsLwzxsfsjFeeStationEnter01 implements Custom {

    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    /**
     * CPC卡或ETC卡的编号
     */
    @Excel(name = "CPC卡或ETC卡的编号")
    @TableField(exist = false)
    private String cardid;

    /**
     * 单片式OBU/CPC卡电量百分比
     */
    @Excel(name = "单片式OBU/CPC卡电量百分比")
    @TableField(exist = false)
    private Long electricalpercentage;

    /**
     * 入站车轴数
     */
    @Excel(name = "入站车轴数")
    @TableField("axle_count")
    private Long enaxlecount;

    /**
     * 入站时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "入站时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("entime")
    private Date entime;

    /**
     * 入口车道hex
     */
    @Excel(name = "入口车道hex")
    @TableField(exist = false)
    private String entolllanehex;

    /**
     * 入口车道id
     */
    @Excel(name = "入口车道id")
    @TableField(exist = false)
    private String entolllaneid;

    /**
     * 入口收费站编码
     */
    @Excel(name = "入口收费站编码")
    @TableField(exist = false)
    private String entollstationid;

    /**
     * 入口称重
     */
    @Excel(name = "入口称重")
    @TableField("en_weight")
    private BigDecimal enweight;

    /**
     * 车牌号+车牌类型
     */
    @Excel(name = "车牌号+车牌类型")
    @TableField("plate")
    private String identifyvehicleid;

    /**
     * 车道类型
     */
    @Excel(name = "车道类型")
    @TableField(exist = false)
    private String lanetype;

    /**
     * 介质类型
     */
    @Excel(name = "介质类型")
    @TableField(exist = false)
    private String mediatype;

    /**
     * 操作id
     */
    @Excel(name = "操作id")
    @TableField(exist = false)
    private String operid;

    /**
     * 作业媒介
     */
    @Excel(name = "作业媒介")
    @TableField(exist = false)
    private String operationmedia;

    /**
     * 参数
     */
    @Excel(name = "参数")
    @TableField(exist = false)
    private String params;

    /**
     * 通行id
     */
    @Excel(name = "通行id")
    @TableField(exist = false)
    private String passid;

    /**
     * 接收时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "接收时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("receivetime")
    private Date receivetime;

    /**
     * 工班号
     */
    @Excel(name = "工班号")
    @TableField(exist = false)
    private String shift;

    /**
     * 标记状态
     */
    @Excel(name = "标记状态")
    @TableField(exist = false)
    private String signstatus;

    /**
     * 特殊类型
     */
    @Excel(name = "特殊类型")
    @TableField(exist = false)
    private String specialtype;

    /**
     * TAC码
     */
    @Excel(name = "TAC码")
    @TableField(exist = false)
    private String tac;

    /**
     * 终端机编号
     */
    @Excel(name = "终端机编号")
    @TableField(exist = false)
    private String terminalno;

    /**
     * PSAM卡脱机交易序列号
     */
    @Excel(name = "PSAM卡脱机交易序列号")
    @TableField(exist = false)
    private String terminaltransno;

    /**
     * 交易金额
     */
    @Excel(name = "交易金额")
    @TableField("trans_fee")
    private BigDecimal transfee;

    /**
     * 交易类型
     */
    @Excel(name = "交易类型")
    @TableField(exist = false)
    private String transtype;

    /**
     * 总数
     */
    @Excel(name = "总数")
    @TableField(exist = false)
    private Long vcount;

    /**
     * 车种
     */
    @Excel(name = "车种")
    @TableField(exist = false)
    private String vehicleclass;

    /**
     * 车牌号+车牌类型
     */
    @Excel(name = "车牌号+车牌类型")
    @TableField(exist = false)
    private String vehicleid;

    /**
     * 车辆识别标识
     */
    @Excel(name = "车辆识别标识")
    @TableField(exist = false)
    private String vehiclesign;

    /**
     * 车牌识别流水号
     */
    @Excel(name = "车牌识别流水号")
    @TableField(exist = false)
    private String vehiclesignid;

    /**
     * 车辆类型
     */
    @Excel(name = "车辆类型")
    @TableField(exist = false)
    private String vehicletype;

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
    @TableField(exist = false)
    private String gradeLevel;

    /** cid */
    @Excel(name = "cid")
    @TableField(exist = false)
    private String cid;

    @TableField(exist = false)
    private List<String> cidList;
}
