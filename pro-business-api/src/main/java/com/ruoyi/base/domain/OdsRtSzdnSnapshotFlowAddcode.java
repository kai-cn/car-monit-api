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
 * 门架抓拍流水对象 ods_rt_szdn_snapshot_flow_addcode
 *
 * @author ruoyi
 * @date 2025-08-29
 */
@Data
@TableName(value = "ods_rt_szdn_snapshot_flow_addcode", schema = "jl_data01")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsRtSzdnSnapshotFlowAddcode implements Custom {

    /** 主键 */
    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    /** 数据类型 */
    @Excel(name = "数据类型")
    @TableField(exist = false)
    private String datasource;

    /** 设备类型 */
    @Excel(name = "设备类型")
    @TableField(exist = false)
    private String cameratype;

    /** 设备编号 */
    @Excel(name = "设备编号")
    @TableField(exist = false)
    private String deviceid;

    /** 门架编号（分离） */
    @Excel(name = "门架编号", readConverterExp = "分=离")
    @TableField(exist = false)
    private String gantrycode;

    /** 门架名称 */
    @Excel(name = "门架名称")
    @TableField(exist = false)
    private String gantryname;

    /** 所属路线编码 */
    @Excel(name = "所属路线编码")
    @TableField(exist = false)
    private String roadcode;

    /** 所属路线名称 */
    @Excel(name = "所属路线名称")
    @TableField(exist = false)
    private String roadname;

    /** 所属路段编码 */
    @Excel(name = "所属路段编码")
    @TableField(exist = false)
    private String sectioncode;

    /** 所属路段名称 */
    @Excel(name = "所属路段名称")
    @TableField(exist = false)
    private String sectionname;

    /** 所属收费站编码 */
    @Excel(name = "所属收费站编码")
    @TableField(exist = false)
    private String tollcode;

    /** 所属收费站名称 */
    @Excel(name = "所属收费站名称")
    @TableField(exist = false)
    private String tollname;

    /** 所属管理中心机构编码 */
    @Excel(name = "所属管理中心机构编码")
    @TableField(exist = false)
    private String orgcode;

    /** 所属管理中心机构名称 */
    @Excel(name = "所属管理中心机构名称")
    @TableField(exist = false)
    private String orgname;

    /** 方向（0: 上行，1: 下行） */
    @Excel(name = "方向", readConverterExp = "0=:,上=行，1:,下=行")
    @TableField("direction")
    private Integer direction;

    /** 门架二进制编号 */
    @Excel(name = "门架二进制编号")
    @TableField(exist = false)
    private String hexcode;

    /** 桩号 */
    @Excel(name = "桩号")
    @TableField(exist = false)
    private String pileno;

    /** 经度 */
    @Excel(name = "经度")
    @TableField(exist = false)
    private BigDecimal lon;

    /** 纬度 */
    @Excel(name = "纬度")
    @TableField(exist = false)
    private BigDecimal lat;

    /** 设备IP */
    @Excel(name = "设备IP")
    @TableField(exist = false)
    private String deviceip;

    /** 站点ID */
    @Excel(name = "站点ID")
    @TableField("siteid")
    private Long siteid;

    /** 车道编号 */
    @Excel(name = "车道编号")
    @TableField("laneid")
    private Integer laneid;

    /** 抓拍时间Unix格式 */
    @Excel(name = "抓拍时间Unix格式")
    @TableField(exist = false)
    private Long snapshottimeunix;

    /** 抓拍时间 */
    @TableField("snapshottime")
    private Date snapshottime;

    /** 接收时间Unix格式 */
    @Excel(name = "接收时间Unix格式")
    @TableField(exist = false)
    private Long receivedtimeunix;

    /** 接收时间 */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "接收时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("receivedtime")
    private Date receivedtime;

    /** 车牌号 */
    @Excel(name = "车牌号")
    @TableField("plate")
    private String platenumber;

    /** 车牌颜色 */
    @Excel(name = "车牌颜色")
    @TableField(exist = false)
    private String platecolor;

    /** 车牌颜色编码 */
    @Excel(name = "车牌颜色编码")
    @TableField("plate_color")
    private Integer platecolorcode;

    /** 车牌类型 */
    @Excel(name = "车牌类型")
    @TableField(exist = false)
    private String platetype;

    /** 车牌类型编码 */
    @Excel(name = "车牌类型编码")
    @TableField("plate_type")
    private Integer platetypecode;

    /** 车牌置信度 */
    @Excel(name = "车牌置信度")
    @TableField("plate_confidence")
    private Integer plateconfidence;

    /** 车辆品牌 */
    @Excel(name = "车辆品牌")
    @TableField(exist = false)
    private String carbrand;

    /** 车辆颜色 */
    @Excel(name = "车辆颜色")
    @TableField(exist = false)
    private String carcolor;

    /** 车辆颜色编码 */
    @Excel(name = "车辆颜色编码")
    @TableField("car_color")
    private Integer carcolorcode;

    /** 车辆类型 */
    @Excel(name = "车辆类型")
    @TableField(exist = false)
    private String cartype;

    /** 车辆类型编码 */
    @Excel(name = "车辆类型编码")
    @TableField("car_type")
    private Integer cartypecode;

    /** 行驶方向 */
    @Excel(name = "行驶方向")
    @TableField(exist = false)
    private String cardirection;

    /** 图片路径 */
    @Excel(name = "图片路径")
    @TableField("snap_picture_path")
    private String snappicturepath;

    /** 加载时间 */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "加载时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("loadtime")
    private Date loadtime;

    /** 分类分级 */
    @Excel(name = "分类分级")
    @TableField("gradelevel")
    private Integer gradelevel;

    /** uuid */
    @Excel(name = "uuid")
    @TableField(exist = false)
    private String datauuid;

    /** 备用字段 */
    @Excel(name = "备用字段")
    @TableField(exist = false)
    private String reserve3;

    // 临时生成ID
    @TableField(exist = false)
    private String id;

    // 临时生成ID
    @TableField(exist = false)
    private String snapshottimeStr;

    // 时间查询
    @TableField(exist = false)
    private String applyTime1;

    @TableField(exist = false)
    private String applyTime2;

    @TableField(exist = false)
    private String queryUuids;

    @TableField(exist = false)
    private String flag;// 标识位


    /** 所属路段编码 */
    @TableField(exist = false)
    private String sectionCodeStr;

    /**
     * 1收费站、2门架、3服务区
     */
    @TableField(exist = false)
    private String type;

    /**
     * 编码
     */
    @TableField(exist = false)
    private String code;

    /**
     * 对象集合
     */
    @TableField(exist = false)
    List<String> codeList;


    /**
     * 对象集合
     */
    @TableField(exist = false)
    List<String> sectionList;


    // 起始界面
    @TableField(exist = false)
    private Integer startNum;

    // 最后的界面
    @TableField(exist = false)
    private Integer endNum;

}
