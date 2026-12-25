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
 * 省界抓拍对象 ods_rt_szdn_snapshot_flow_provcapture_addcode
 *
 * @author ruoyi
 * @date 2025-09-18
 */
@Data
@TableName("ods_rt_szdn_snapshot_flow_provcapture_addcode")
@Accessors(chain = true)
@EqualsAndHashCode(callSuper = false)
public class OdsRtSzdnSnapshotFlowProvcaptureAddcode implements Custom {

    @TableId(value = "big_id", type = IdType.ASSIGN_ID)
    @JsonSerialize(using = ToStringSerializer.class)
    private Long bigId;

    @TableField(exist = false)
    private String deviceip;

    @TableField(exist = false)
    private Long tailcapturetimeunix;

    @TableField("tailcapturetime")
    private Date tailcapturetime;

    @TableField(exist = false)
    private String extendattribute;

    @TableField(exist = false)
    private Integer smallsideimagewidth;

    @TableField(exist = false)
    private String axletype;

    /**
     * 小侧图高度
     */
    @Excel(name = "小侧图高度")
    @TableField(exist = false)
    private Integer smallsideimageheight;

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
     * 遮挡信息
     */
    @Excel(name = "遮挡信息")
    @TableField(exist = false)
    private String cover;

    /**
     * 平均可信度
     */
    @Excel(name = "平均可信度")
    @TableField("avg_authority")
    private Integer averageauthoritative;

    /**
     * 车头车道号
     */
    @Excel(name = "车头车道号")
    @TableField("head_lane")
    private Integer headlanecode;

    /**
     * 特殊车辆标识
     */
    @Excel(name = "特殊车辆标识")
    @TableField("special_vehicle")
    private Integer specialvehicle;

    /**
     * 车长
     */
    @Excel(name = "车长")
    @TableField("car_length")
    private Integer carlength;

    /**
     * 结果类型
     */
    @Excel(name = "结果类型")
    @TableField(exist = false)
    private String resulttype;

    /**
     * 车高
     */
    @Excel(name = "车高")
    @TableField("car_height")
    private Integer carhight;

    /**
     * 车型编码
     */
    @Excel(name = "车型编码")
    @TableField("car_model_code")
    private Integer carmodelscode;

    /**
     * 车型
     */
    @Excel(name = "车型")
    @TableField(exist = false)
    private String carmodels;

    /**
     * 车道位置
     */
    @Excel(name = "车道位置")
    @TableField(exist = false)
    private String laneposition;

    /**
     * 首字可信度
     */
    @Excel(name = "首字可信度")
    @TableField("first_authority")
    private Integer firstauthoritative;

    /**
     * 车尾车牌图高度
     */
    @Excel(name = "车尾车牌图高度")
    @TableField(exist = false)
    private Integer tailplateimageheight;

    /**
     * 车轴数
     */
    @Excel(name = "车轴数")
    @TableField("axle_count")
    private Integer axlecount;

    /**
     * 车牌图宽度
     */
    @Excel(name = "车牌图宽度")
    @TableField(exist = false)
    private Integer plateimagewidth;

    /**
     * 特殊类别
     */
    @Excel(name = "特殊类别")
    @TableField(exist = false)
    private String specialclass;

    /**
     * 车尾车牌号
     */
    @Excel(name = "车尾车牌号")
    @TableField("tail_plate")
    private String tailplatenumber;

    /**
     * 车尾图路径
     */
    @Excel(name = "车尾图路径")
    @TableField(exist = false)
    private String tailimage;

    /**
     * 车身图采集时间(Unix时间戳)
     */
    @Excel(name = "车身图采集时间(Unix时间戳)")
    @TableField(exist = false)
    private Long sidecapturetimeunix;

    /**
     * 车身图采集时间(可读格式)
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "车身图采集时间(可读格式)", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("sidecapturetime")
    private Date sidecapturetime;

    /**
     * 车身车道号
     */
    @Excel(name = "车身车道号")
    @TableField("side_lane")
    private Integer sidelanecode;

    /**
     * 轴距
     */
    @Excel(name = "轴距")
    @TableField("wheel_base")
    private Integer wheelbase;

    /**
     * 附加信息
     */
    @Excel(name = "附加信息")
    @TableField(exist = false)
    private String attached;

    /**
     * 车轮数量
     */
    @Excel(name = "车轮数量")
    @TableField("wheel_count")
    private Integer wheelcount;

    /**
     * 全局唯一标识符
     */
    @Excel(name = "全局唯一标识符")
    @TableField(exist = false)
    private String guid;

    /**
     * 车身图宽度
     */
    @Excel(name = "车身图宽度")
    @TableField(exist = false)
    private Integer sideimagewidth;

    /**
     * 车牌图高度
     */
    @Excel(name = "车牌图高度")
    @TableField(exist = false)
    private Integer plateimageheight;

    /**
     * 数据来源
     */
    @Excel(name = "数据来源")
    @TableField(exist = false)
    private String datasource;

    /**
     * 车辆分类
     */
    @Excel(name = "车辆分类")
    @TableField(exist = false)
    private String carclass;

    /**
     * 门架编号
     */
    @Excel(name = "门架编号")
    @TableField(exist = false)
    private String gantryid;

    /**
     * 小侧图路径
     */
    @Excel(name = "小侧图路径")
    @TableField(exist = false)
    private String smallsideimage;

    /**
     * 车头图高度
     */
    @Excel(name = "车头图高度")
    @TableField(exist = false)
    private Integer headimageheight;

    /**
     * 车侧拍摄场景编码
     */
    @Excel(name = "车侧拍摄场景编码")
    @TableField("side_scene_type")
    private Integer sidescenetypecode;

    /**
     * 车侧拍摄场景
     */
    @Excel(name = "车侧拍摄场景")
    @TableField(exist = false)
    private String sidescenetype;

    /**
     * 车尾图宽度
     */
    @Excel(name = "车尾图宽度")
    @TableField(exist = false)
    private Integer tailimagewidth;

    /**
     * 环境状态
     */
    @Excel(name = "环境状态")
    @TableField(exist = false)
    private String envstate;

    /**
     * 车头拍摄场景编码
     */
    @Excel(name = "车头拍摄场景编码")
    @TableField("head_scene_type")
    private Integer headscenetypecode;

    /**
     * 车头拍摄场景
     */
    @Excel(name = "车头拍摄场景")
    @TableField(exist = false)
    private String headscenetype;

    /**
     * 车侧行驶方向编码
     */
    @Excel(name = "车侧行驶方向编码")
    @TableField("side_direction")
    private Integer sidedrivingdirectioncode;

    /**
     * 车侧行驶方向
     */
    @Excel(name = "车侧行驶方向")
    @TableField(exist = false)
    private String sidedrivingdirection;

    /**
     * 车身图高度
     */
    @Excel(name = "车身图高度")
    @TableField(exist = false)
    private Integer sideimageheight;

    /**
     * 车速
     */
    @Excel(name = "车速")
    @TableField(exist = false)
    private String speed;

    /**
     * 车尾车牌图路径
     */
    @Excel(name = "车尾车牌图路径")
    @TableField(exist = false)
    private String tailplateimage;

    /**
     * 车头行驶方向编码
     */
    @Excel(name = "车头行驶方向编码")
    @TableField("head_direction")
    private Integer headdrivingdirectioncode;

    /**
     * 车头行驶方向
     */
    @Excel(name = "车头行驶方向")
    @TableField(exist = false)
    private String headdrivingdirection;

    /**
     * 车辆类型
     */
    @Excel(name = "车辆类型")
    @TableField(exist = false)
    private String cartype;

    /**
     * 车牌图路径
     */
    @Excel(name = "车牌图路径")
    @TableField("plate_image")
    private String plateimage;

    /**
     * 变道信息
     */
    @Excel(name = "变道信息")
    @TableField(exist = false)
    private String changelane;

    /**
     * 车身图路径
     */
    @Excel(name = "车身图路径")
    @TableField("side_image")
    private String sideimage;

    /**
     * 车尾车牌位置
     */
    @Excel(name = "车尾车牌位置")
    @TableField(exist = false)
    private String tailplateposition;

    /**
     * 车头图宽度
     */
    @Excel(name = "车头图宽度")
    @TableField(exist = false)
    private Integer headimagewidth;

    /**
     * 车头图路径
     */
    @Excel(name = "车头图路径")
    @TableField("head_image")
    private String headimage;

    /**
     * 车重
     */
    @Excel(name = "车重")
    @TableField("car_weight")
    private Integer carweight;

    /**
     * 车尾图高度
     */
    @Excel(name = "车尾图高度")
    @TableField(exist = false)
    private Integer tailimageheight;

    /**
     * 设备编号
     */
    @Excel(name = "设备编号")
    @TableField(exist = false)
    private String devicecode;

    /**
     * 车牌号码
     */
    @Excel(name = "车牌号码")
    @TableField("plate")
    private String platenumber;

    /**
     * 车尾车牌颜色编码
     */
    @Excel(name = "车尾车牌颜色编码")
    @TableField("tail_plate_color")
    private Integer tailplatecolorcode;

    /**
     * 车尾车牌颜色
     */
    @Excel(name = "车尾车牌颜色")
    @TableField(exist = false)
    private String tailplatecolor;

    /**
     * 上传时间(Unix时间戳)
     */
    @Excel(name = "上传时间(Unix时间戳)")
    @TableField(exist = false)
    private Long uploadtimeunix;

    /**
     * 上传时间(可读格式)
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "上传时间(可读格式)", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("uploadtime")
    private Date uploadtime;

    /**
     * 假轴数
     */
    @Excel(name = "假轴数")
    @TableField(exist = false)
    private Integer impostoraxlecount;

    /**
     * 车尾车道号
     */
    @Excel(name = "车尾车道号")
    @TableField("tail_lane")
    private Integer taillanecode;

    /**
     * 站点ID
     */
    @Excel(name = "站点ID")
    @TableField("siteid")
    private Integer siteid;

    /**
     * 车头图采集时间(Unix时间戳)
     */
    @Excel(name = "车头图采集时间(Unix时间戳)")
    @TableField(exist = false)
    private Long headcapturetimeunix;

    /**
     * 车头图采集时间(可读格式)
     */
    @JsonFormat(pattern = "yyyy-MM-dd")
    @Excel(name = "车头图采集时间(可读格式)", width = 30, dateFormat = "yyyy-MM-dd")
    @TableField("headcapturetime")
    private Date headcapturetime;

    /**
     * 车牌位置
     */
    @Excel(name = "车牌位置")
    @TableField(exist = false)
    private String plateposition;

    /**
     * 车尾车牌图宽度
     */
    @Excel(name = "车尾车牌图宽度")
    @TableField(exist = false)
    private Integer tailplateimagewidth;

    @TableField("loadtime")
    private Date loadtime;

    @TableField("grade_level")
    private Integer gradelevel;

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
