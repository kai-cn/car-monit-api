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
 * 收费站抓拍对象 ods_rt_szdn_snapshot_flow_stationcapture_addcode
 *
 * @author ruoyi
 * @date 2025-09-18
 */
@Data
@TableName("ods_rt_szdn_snapshot_flow_stationcapture_addcode")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsRtSzdnSnapshotFlowStationcaptureAddcode implements Custom {

    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    /**
     * 数据类型
     */
    @Excel(name = "数据类型")
    @TableField(exist = false)
    private String datasource;

    /**
     * 设备类型
     */
    @Excel(name = "设备类型")
    @TableField(exist = false)
    private String cameratype;

    /**
     * 设备编号
     */
    @Excel(name = "设备编号")
    @TableField(exist = false)
    private String deviceid;

    /**
     * 设备IP
     */
    @Excel(name = "设备IP")
    @TableField(exist = false)
    private String deviceip;

    /**
     * 收费站编码
     */
    @Excel(name = "收费站编码")
    @TableField(exist = false)
    private String tollcode;

    /**
     * 收费站名称
     */
    @Excel(name = "收费站名称")
    @TableField(exist = false)
    private String tollname;

    /**
     * 组织机构编码
     */
    @Excel(name = "组织机构编码")
    @TableField("org_id")
    private Long orgcode;

    /**
     * 站点ID
     */
    @Excel(name = "站点ID")
    @TableField("siteid")
    private Long siteid;

    /**
     * 车道编号
     */
    @Excel(name = "车道编号")
    @TableField("laneid")
    private Integer laneid;

    /**
     * 抓拍时间Unix格式
     */
    @Excel(name = "抓拍时间Unix格式")
    @TableField(exist = false)
    private Long snapshottimeunix;

    /**
     * 抓拍时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "抓拍时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("snapshottime")
    private Date snapshottime;

    /**
     * 接收时间Unix格式
     */
    @Excel(name = "接收时间Unix格式")
    @TableField(exist = false)
    private Long receivedtimeunix;

    /**
     * 接收时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "接收时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("receivedtime")
    private Date receivedtime;

    /**
     * 车牌号
     */
    @Excel(name = "车牌号")
    @TableField("plate")
    private String platenumber;

    /**
     * 车牌颜色编码
     */
    @Excel(name = "车牌颜色编码")
    @TableField("plate_color")
    private Integer platecolorcode;

    /**
     * 车牌颜色
     */
    @Excel(name = "车牌颜色")
    @TableField(exist = false)
    private String platecolor;

    /**
     * 车牌类型编码
     */
    @Excel(name = "车牌类型编码")
    @TableField("plate_type")
    private Integer platetypecode;

    /**
     * 车牌类型
     */
    @Excel(name = "车牌类型")
    @TableField(exist = false)
    private String platetype;

    /**
     * 车牌置信度
     */
    @Excel(name = "车牌置信度")
    @TableField("plate_confidence")
    private Integer plateconfidence;

    /**
     * 车辆品牌
     */
    @Excel(name = "车辆品牌")
    @TableField(exist = false)
    private String carbrand;

    /**
     * 车辆颜色编码
     */
    @Excel(name = "车辆颜色编码")
    @TableField("car_color")
    private Integer carcolorcode;

    /**
     * 车辆颜色
     */
    @Excel(name = "车辆颜色")
    @TableField(exist = false)
    private String carcolor;

    /**
     * 车辆类型编码
     */
    @Excel(name = "车辆类型编码")
    @TableField("car_type")
    private Integer cartypecode;

    /**
     * 车辆类型
     */
    @Excel(name = "车辆类型")
    @TableField(exist = false)
    private String cartype;

    /**
     * 行驶方向编码
     */
    @Excel(name = "行驶方向编码")
    @TableField("cardirection")
    private Integer cardirectioncode;

    /**
     * 行驶方向
     */
    @Excel(name = "行驶方向")
    @TableField(exist = false)
    private String cardirection;

    /**
     * 图片路径
     */
    @Excel(name = "图片路径")
    @TableField("snap_picture_path")
    private String snappicturepath;

    /**
     * 加载时间
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "加载时间", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("loadtime")
    private Date loadtime;

    /**
     * 分类分级
     */
    @Excel(name = "分类分级")
    @TableField("gradelevel")
    private Integer gradelevel;

    @TableField(exist = false)
    private String datauuid;

    @TableField(exist = false)
    private String maindirection;

    @TableField(exist = false)
    private String maindirectionname;

    @TableField(exist = false)
    private String reserve3;

    @TableField(exist = false)
    private String queryUuids;

    // 时间查询
    @TableField(exist = false)
    private String applyTime1;

    @TableField(exist = false)
    private String applyTime2;


}
