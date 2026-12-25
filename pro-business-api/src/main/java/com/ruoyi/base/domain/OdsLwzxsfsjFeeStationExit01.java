package com.ruoyi.base.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;
import tools.jackson.databind.ser.std.ToStringSerializer;
import tools.jackson.databind.annotation.JsonSerialize;
import com.fasterxml.jackson.annotation.JsonFormat;
import com.ruoyi.common.annotation.Excel;
import com.ruoyi.common.core.domain.Custom;
import lombok.Data;
import lombok.EqualsAndHashCode;
import lombok.experimental.Accessors;

import java.math.BigDecimal;
import java.util.Date;
import java.util.List;

/**
 * 收费站出口流水对象 ods_lwzxsfsj_fee_station_exit_01
 *
 * @author ruoyi
 * @date 2025-08-29
 */
@Data
@TableName("ods_lwzxsfsj_fee_station_exit_01")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsLwzxsfsjFeeStationExit01 implements Custom {

    /** 主键 */
    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    /** 实际计费方式 */
    @Excel(name = "实际计费方式")
    @TableField(exist = false)
    private String actualfeeclass;

    /** 车轴数 */
    @Excel(name = "车轴数")
    @TableField("axle_count")
    private Integer axlecount;

    /** 优惠金额 */
    @Excel(name = "优惠金额")
    @TableField("discount_fee")
    private Long discountfee;

    /** 单片式OBU/CPC卡电量百分比 */
    @Excel(name = "单片式OBU/CPC卡电量百分比")
    @TableField(exist = false)
    private Integer electricalpercentage;

    /** 入站车轴数 */
    @Excel(name = "入站车轴数")
    @TableField("en_axle_count")
    private Integer enaxlecount;

    /** 进站时间 */
    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    @Excel(name = "进站时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("entime")
    private Date entime;

    /** 入口车道hex */
    @Excel(name = "入口车道hex")
    @TableField(exist = false)
    private String entolllanehex;

    /** 进站收费站车道号 */
    @Excel(name = "进站收费站车道号")
    @TableField(exist = false)
    private String entolllaneid;

    /** 入口收费站编码 */
    @Excel(name = "入口收费站编码")
    @TableField(exist = false)
    private String entollstationid;

    /** 入口收费站名称 */
    @Excel(name = "入口收费站名称")
    @TableField(exist = false)
    private String entollstationname;

    /** 入口车种 */
    @Excel(name = "入口车种")
    @TableField(exist = false)
    private Integer envehicleclass;

    /** 入口车牌号+车牌类型 */
    @Excel(name = "入口车牌号+车牌类型")
    @TableField(exist = false)
    private String envehicleid;

    /** 入口车型 */
    @Excel(name = "入口车型")
    @TableField(exist = false)
    private Integer envehicletype;

    /** 入口称重 */
    @Excel(name = "入口称重")
    @TableField("en_weight")
    private Long enweight;

    /** 入口操作人员id */
    @Excel(name = "入口操作人员id")
    @TableField(exist = false)
    private String entryoperatorid;

    /** 出站时间 */
    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    @Excel(name = "出站时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("extime")
    private Date extime;

    /** 出口车道号编码 */
    @Excel(name = "出口车道号编码")
    @TableField(exist = false)
    private String extolllaneid;

    /** 出口收费站编码 */
    @Excel(name = "出口收费站编码")
    @TableField(exist = false)
    private String extollstationid;

    /** 出口收费站名称 */
    @Excel(name = "出口收费站名称")
    @TableField(exist = false)
    private String extollstationname;

    /** 出口车种 */
    @Excel(name = "出口车种")
    @TableField("vehicle_class")
    private Integer exvehicleclass;

    /** 出口车牌号+车牌类型 */
    @Excel(name = "出口车牌号+车牌类型")
    @TableField("plate")
    private String exvehicleid;

    /** 出口车型 */
    @Excel(name = "出口车型")
    @TableField("vehicle_type")
    private Integer exvehicletype;

    /** 费用 */
    @Excel(name = "费用")
    @TableField("fee")
    private Long fee;

    /** 出口称重 */
    @Excel(name = "出口称重")
    @TableField("ex_weight")
    private Long exweight;

    /** 费显显示信息 */
    @Excel(name = "费显显示信息")
    @TableField(exist = false)
    private String feeboardplay;

    /** 收费里程 */
    @Excel(name = "收费里程")
    @TableField("fee_mileage")
    private Long feemileage;

    /** 开票标识 */
    @Excel(name = "开票标识")
    @TableField(exist = false)
    private String identification;

    /** 交易金额占比 */
    @Excel(name = "交易金额占比")
    @TableField(exist = false)
    private BigDecimal feerate;

    /** 车牌号+车牌类型 */
    @Excel(name = "车牌号+车牌类型")
    @TableField(exist = false)
    private String identifyvehicleid;

    /** 车道类型 */
    @Excel(name = "车道类型")
    @TableField(exist = false)
    private String lanetype;

    /** 介质编码 */
    @Excel(name = "介质编码")
    @TableField(exist = false)
    private String mediano;

    /** 通行介质类型 */
    @Excel(name = "通行介质类型")
    @TableField(exist = false)
    private String mediatype;

    /** 标签无卡累计次数 */
    @Excel(name = "标签无卡累计次数")
    @TableField(exist = false)
    private Integer nocardcount;

    /** OBU序号编码 */
    @Excel(name = "OBU序号编码")
    @TableField(exist = false)
    private String obuid;

    /** OBU 单/双片标识 */
    @Excel(name = "OBU 单/双片标识")
    @TableField(exist = false)
    private String obusign;

    /** 0BU 总累计交易金额 */
    @Excel(name = "0BU 总累计交易金额")
    @TableField(exist = false)
    private Long obutotalamount;

    /** OBU累计优惠后通行费金额 */
    @Excel(name = "OBU累计优惠后通行费金额")
    @TableField(exist = false)
    private Long obutotaldiscountamount;

    /** 参数 */
    @Excel(name = "参数")
    @TableField(exist = false)
    private String params;

    /** 操作id */
    @Excel(name = "操作id")
    @TableField(exist = false)
    private String operid;

    /** 通行id */
    @Excel(name = "通行id")
    @TableField(exist = false)
    private String passid;

    /** 支付id */
    @Excel(name = "支付id")
    @TableField(exist = false)
    private String paycardid;

    /** 应收金额 */
    @Excel(name = "应收金额")
    @TableField("pay_fee")
    private Long payfee;

    /** 支付类型 */
    @Excel(name = "支付类型")
    @TableField(exist = false)
    private String paytype;

    /** $column.columnComment */
    @TableField(exist = false)
    private Long provfee;

    /** 本省交易成功次数 */
    @Excel(name = "本省交易成功次数")
    @TableField("prov_trans_count")
    private Integer provtranscount;

    /** 通行省份个数 */
    @Excel(name = "通行省份个数")
    @TableField("province_count")
    private Integer provincecount;

    /** 工班号 */
    @Excel(name = "工班号")
    @TableField(exist = false)
    private String shift;

    /** 接收时间 */
    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    @Excel(name = "接收时间", width = 30, dateFormat = "yyyy-MM-dd HH:mm:ss")
    @TableField("receivetime")
    private Date receivetime;

    /** 最短收费金额 */
    @Excel(name = "最短收费金额")
    @TableField(exist = false)
    private Long shortfee;

    /** 最短路径里程数 */
    @Excel(name = "最短路径里程数")
    @TableField(exist = false)
    private Long shortfeemileage;

    /** 标记状态 */
    @Excel(name = "标记状态")
    @TableField(exist = false)
    private String signstatus;

    /** 全网最小费额费率版本号 */
    @Excel(name = "全网最小费额费率版本号")
    @TableField(exist = false)
    private String spcrateversion;

    /** TAC码 */
    @Excel(name = "TAC码")
    @TableField(exist = false)
    private String tac;

    /** 特殊类型 */
    @Excel(name = "特殊类型")
    @TableField(exist = false)
    private String specialtype;

    /** 多条省内交易信息 */
    @Excel(name = "多条省内交易信息")
    @TableField(exist = false)
    private String splitprovince;

    /** 终端机编号 */
    @Excel(name = "终端机编号")
    @TableField(exist = false)
    private String terminalno;

    /** PSAM卡脱机交易序列号 */
    @Excel(name = "PSAM卡脱机交易序列号")
    @TableField(exist = false)
    private String terminaltransno;

    /** 卡面扣费金额 */
    @Excel(name = "卡面扣费金额")
    @TableField("trans_fee")
    private Long transfee;

    /** 交易支付类型 */
    @Excel(name = "交易支付类型")
    @TableField(exist = false)
    private String transpaytype;

    /** 交易类型标识 */
    @Excel(name = "交易类型标识")
    @TableField(exist = false)
    private String transtype;

    /** 加载时间 */
    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    @Excel(name = "加载时间", width = 30, dateFormat = "yyyy-MM-dd HH:mm:ss")
    @TableField("load_time")
    private Date loadTime;

    /** 车辆状态标识 */
    @Excel(name = "车辆状态标识")
    @TableField(exist = false)
    private String vehiclesign;

    /** 分类分级 */
    @Excel(name = "分类分级")
    @TableField(exist = false)
    private String gradeLevel;

    /** 车牌识别流水号 */
    @Excel(name = "车牌识别流水号")
    @TableField(exist = false)
    private String vehiclesignid;

    /** cid */
    @Excel(name = "cid")
    @TableField(exist = false)
    private String cid;

    @TableField(exist = false)
    private List<String> cidList;


}
