-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 scripts/gen_lake_migrations.py 从 lakehouse.gold.tables.GOLD_TABLES 生成，**请勿手改**。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）
-- 校验：PYTHONPATH=src python3 scripts/gen_lake_migrations.py --check

-- 门架 5 分钟流量；只保留 7 天（03 §5.5），长期趋势读 1h 表
CREATE TABLE IF NOT EXISTS lake.gold.dws_gantry_traffic_5m (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  gantry_id              string         NOT NULL COMMENT '门架稳定 ID；全省口径行为 *',
  travel_direction       string         NOT NULL COMMENT 'UP/DOWN/UNKNOWN（09 §1.5）',
  capture_cnt            bigint         COMMENT 'traffic.flow.series / traffic.rank.gantry：门架抓拍事件数',
  total_flow_cnt         bigint         COMMENT 'highway.overview.total_flow：全省去重事件数（仅 * 行）',
  passenger_cnt          bigint         COMMENT 'traffic.flow.passenger：客车事件数（辆，展示除 1e4）',
  truck_cnt              bigint         COMMENT 'traffic.flow.truck：货车事件数（只含 TRUCK）',
  heavy_cnt              bigint         COMMENT '02 §7.3：TRUCK+BUS，与 truck_cnt 不是一回事',
  valid_cnt              bigint         COMMENT '02 §7.3：quality_flags 为空的事件数（有效样本）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(window_start))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 收费站 5 分钟进出；入口/出口流量靠 passage_direction 区分
CREATE TABLE IF NOT EXISTS lake.gold.dws_station_traffic_5m (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  station_id             string         NOT NULL COMMENT '收费站稳定 ID',
  passage_direction      string         NOT NULL COMMENT 'ENTRY/EXIT/NONE/UNKNOWN（09 §1.5）',
  capture_cnt            bigint         COMMENT 'traffic.rank.toll：站内抓拍事件数',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(window_start))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 路段 1 小时流量；由门架事实聚合，不引入第二个去重键
CREATE TABLE IF NOT EXISTS lake.gold.dws_section_traffic_1h (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  section_code           string         NOT NULL COMMENT '管理段编码；03 §4.4 写作 section_id，但 Silver 与 09 §7 的列名是 section_code',
  travel_direction       string         NOT NULL COMMENT 'UP/DOWN/UNKNOWN',
  capture_cnt            bigint         COMMENT 'traffic.rank.section：路段断面流量（取路段内门架）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(window_start))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 省界 1 日过境；跨日去重标 APPROX（09 §1.3）
CREATE TABLE IF NOT EXISTS lake.gold.dws_boundary_traffic_1d (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  boundary_id            string         NOT NULL COMMENT '省界稳定 ID；全省口径行为 *',
  capture_cnt            bigint         COMMENT 'traffic.rank.boundary：省界抓拍事件数',
  distinct_vehicle_cnt   bigint         COMMENT 'boundary.cross_province_flow：去重车辆数（近似）',
  weight_kg_total        bigint         COMMENT 'boundary.weight_total：称重合计 kg（仅 * 行）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 服务区 1 小时进出与在场；在场数是估计值，必须带 approximate 标记
CREATE TABLE IF NOT EXISTS lake.gold.dws_service_area_traffic_1h (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  service_area_id        string         NOT NULL COMMENT '服务区稳定 ID',
  revenue_fen            bigint         COMMENT 'service_area.yesterday_revenue：现金营收（分，展示除 1e6 得万元）',
  on_site_cnt            bigint         COMMENT 'service_area.on_site_estimate：4 小时窗口在场估计（近似）',
  avg_stay_minutes       double         COMMENT 'service_area.avg_stay_minutes：平均停留分钟',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(window_start))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 收费 1 日；金额一律整数分入库，展示层才换算元/万元/亿元
CREATE TABLE IF NOT EXISTS lake.gold.dws_toll_fee_1d (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  station_id             string         NOT NULL COMMENT '收费站稳定 ID；来源列是 exit_station_id（跨省交易按出口站归属，09 §3）',
  org_code               string         NOT NULL COMMENT '管理机构编码',
  fee_fen                bigint         COMMENT 'toll.summary.received_fee：实收（分，不含冲正）',
  transaction_cnt        bigint         COMMENT 'toll.summary.transaction_count：NORMAL 交易笔数',
  yoy_pct                double         COMMENT 'toll.summary.yoy：同比（%），基期无数据为 NULL',
  mom_pct                double         COMMENT 'toll.summary.mom：环比（%），基期无数据为 NULL',
  province_fee_fen       bigint         COMMENT 'highway.overview.received_fee：全省实收（分，仅 * 行）',
  month_income_fen       bigint         COMMENT 'toll.fee_profile.cur_month_income：本月累计（分，仅 * 行）',
  month_ratio_pct        double         COMMENT 'toll.fee_profile.cur_month_ratio：本月占年比（%，仅 * 行）',
  car_truck_ratio        double         COMMENT 'toll.car_truck_flow：客车流量/货车流量（仅 * 行）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 设备 1 日可用性；比率列不可 SUM，混列会被下游加成 >1
CREATE TABLE IF NOT EXISTS lake.gold.dws_equipment_availability_1d (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  device_type            string         NOT NULL COMMENT '设备类型',
  org_code               string         NOT NULL COMMENT '管理机构编码；全省口径行为 *',
  online_rate            double         COMMENT 'equipment.online_rate：在线分钟/应在线分钟',
  completeness_rate      double         COMMENT 'equipment.collection_completeness：实际采样/应采样',
  province_online_rate   double         COMMENT 'highway.overview.equipment_online_rate：全省在线率（仅 * 行）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 事件 1 日；同一事件多次状态变更只计 1 次
CREATE TABLE IF NOT EXISTS lake.gold.dws_incident_1d (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  section_code           string         NOT NULL COMMENT '管理段编码',
  incident_type          string         NOT NULL COMMENT '事件类型',
  incident_cnt           bigint         COMMENT 'incident.count：事件数（按 incident_id 去重）',
  avg_handle_minutes     double         COMMENT 'incident.avg_handle_minutes：平均处置分钟',
  province_incident_cnt  bigint         COMMENT 'highway.overview.incident_count：全省事件数（仅 * 行）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

-- 轨迹 1 日完整性；跨日轨迹归入口日（09 §9.5 实例 5）
CREATE TABLE IF NOT EXISTS lake.gold.dws_trajectory_1d (
  window_start           timestamp      NOT NULL COMMENT '窗口起点（UTC，含）',
  window_end             timestamp      NOT NULL COMMENT '窗口终点（UTC，不含）',
  business_date          date           NOT NULL COMMENT 'Asia/Shanghai 业务日',
  org_code               string         NOT NULL COMMENT '管理机构编码',
  vehicle_type_code      string         NOT NULL COMMENT 'CAR/BUS/TRUCK/OTHER（09 §1.6）',
  complete_rate          double         COMMENT 'trajectory.complete_rate：闭环轨迹占比',
  distinct_vehicle_cnt   bigint         COMMENT 'vehicle.distinct_daily：日 distinct 车辆（90 天内精确）',
  computed_at            timestamp      NOT NULL COMMENT '本次计算时间（UTC）',
  algorithm_version      string         NOT NULL COMMENT '口径算法版本；口径变更必须换版本号（09 §9.2）',
  is_streaming           boolean        NOT NULL COMMENT 'true=流式结果（未闭合窗口），false=批式重算结果（以此为准）',
  quality_flag           string         NOT NULL COMMENT 'OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING'
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');
