--
-- PostgreSQL database dump
--


-- Dumped from database version 18.7 (Debian 18.7-1.pgdg13+5)
-- Dumped by pg_dump version 18.7 (Debian 18.7-1.pgdg13+5)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: jl_identity; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA jl_identity;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: dim_gantry; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_gantry (
    gantry_id smallint NOT NULL,
    gantry_code character varying(32) NOT NULL,
    gantry_name character varying(128),
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id smallint,
    hex_code character varying(32),
    pile_no character varying(32),
    lon integer,
    lat integer,
    device_ip integer
);


--
-- Name: dim_location; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_location (
    location_id integer NOT NULL,
    location_type smallint,
    location_code character varying(64),
    name character varying(128),
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id smallint,
    pile_no character varying(32),
    lon integer,
    lat integer,
    device_ip integer
);


--
-- Name: dim_obu; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_obu (
    obu_id integer NOT NULL,
    obu_sn character varying(32),
    obu_mac bytea,
    plate character varying(16)
);


--
-- Name: dim_org; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_org (
    org_id smallint NOT NULL,
    org_code character varying(32) NOT NULL,
    org_name character varying(128)
);


--
-- Name: dim_plate_color; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_plate_color (
    dict_type character varying(64) NOT NULL,
    code integer NOT NULL,
    name character varying(64) NOT NULL,
    sort integer DEFAULT 0
);


--
-- Name: dim_road; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_road (
    road_id smallint NOT NULL,
    road_code character varying(32) NOT NULL,
    road_name character varying(128)
);


--
-- Name: dim_section; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_section (
    section_id smallint NOT NULL,
    section_code character varying(32) NOT NULL,
    section_name character varying(128)
);


--
-- Name: dim_service_area; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_service_area (
    service_id smallint NOT NULL,
    service_code character varying(32) NOT NULL,
    service_name character varying(128),
    ip_address integer
);


--
-- Name: dim_toll; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.dim_toll (
    toll_id smallint NOT NULL,
    toll_code character varying(32) NOT NULL,
    toll_name character varying(128),
    org_id smallint,
    hex_code character varying(32),
    source character varying(32)
);


--
-- Name: ods_cxzt_fwqclls; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_cxzt_fwqclls (
    big_id bigint CONSTRAINT ods_cxzt_fwqclls_opt2_big_id_not_null NOT NULL,
    crosstime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    vehicle_brand smallint,
    roll_vehicle_type smallint,
    direction smallint,
    plate_type smallint,
    danger_mark smallint,
    axle_count smallint,
    device_id smallint,
    ip_address integer,
    service_id smallint,
    vehicle_type smallint,
    grade_level smallint,
    plate character varying(16),
    datauuid uuid
);


--
-- Name: ods_lwzxsfsj_fee_records_01; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_records_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_records_01_opt2_big_id_not_null NOT NULL,
    transtime timestamp(6) without time zone,
    entime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    lastgantrytime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    gantry_id smallint,
    gantry_type smallint,
    gantry_order_num integer,
    entry_station_id smallint,
    entry_lane_id smallint,
    plate_color smallint,
    media_type smallint,
    trade_type smallint,
    trans_type smallint,
    service_type smallint,
    axle_count smallint,
    total_weight integer,
    obu_id integer,
    fee integer,
    pay_fee integer,
    discount_fee integer,
    fee_mileage integer,
    path_fit_flag smallint,
    match_status smallint,
    deal_status smallint,
    pass_state smallint,
    obu_pass_state smallint,
    trade_result smallint,
    obu_trade_result smallint,
    rate_fit_count smallint,
    rate_version smallint,
    grade_level smallint,
    plate character varying(16),
    vehicle_class smallint,
    vehicle_type smallint,
    trans_fee integer,
    terminal_no bigint,
    terminal_trans_no bigint,
    entry_lane_type smallint,
    cid_legacy character varying(36),
    cid uuid
);


--
-- Name: ods_lwzxsfsj_fee_records_01_ext; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_records_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_records_01_ext_opt2_big_id_not_null NOT NULL,
    algorithm_identifier smallint,
    antenna_id smallint,
    balance_after bigint,
    balance_before bigint,
    card_fee_sum_after bigint,
    card_fee_sum_before bigint,
    computer_order smallint,
    consume_time integer,
    cpu_card_id character varying(16),
    cpu_card_type smallint,
    cpu_end_date character varying(12),
    cpu_issue_id character varying(16),
    cpu_net_id character varying(4),
    cpu_start_date character varying(12),
    cpu_version character varying(2),
    discount_fee_group character varying(128),
    fee_calc_result smallint,
    fee_calc_special smallint,
    fee_calc_specials smallint,
    fee_group character varying(160),
    fee_info1 character varying(384),
    fee_info2 character varying(192),
    fee_info3 character varying(160),
    fee_prov_begin_hex character varying(8),
    fee_spare1 character varying(8),
    fee_spare2 character varying(8),
    gantry_hex_opposite character varying(16),
    key_version character varying(2),
    last_gantry_hex character varying(8),
    nocard_times_after smallint,
    nocard_times_before smallint,
    obu_electrical smallint,
    obu_end_date character varying(8),
    obu_fee_sum_after integer,
    obu_fee_sum_before integer,
    obu_info_type_read smallint,
    obu_info_type_write smallint,
    obu_issue_id character varying(16),
    obu_last_gantry_hex character varying(8),
    obu_mileage_after integer,
    obu_mileage_before integer,
    obu_pay_fee_sum_after integer,
    obu_pay_fee_sum_before integer,
    obu_prov_fee_sum_after integer,
    obu_prov_fee_sum_before integer,
    obu_prov_pay_fee_sum_after integer,
    obu_prov_pay_fee_sum_before integer,
    obu_prov_trade_succ_num_after integer,
    obu_prov_trade_succ_num_before integer,
    obu_sign smallint,
    obu_start_date character varying(8),
    obu_state character varying(4),
    obu_total_trade_succ_num_after integer,
    obu_total_trade_succ_num_before integer,
    obu_version character varying(2),
    pay_fee_group character varying(160),
    prov_min_fee integer,
    province_num_after smallint,
    province_num_before smallint,
    rate_compute smallint,
    read_ciphertext_verify smallint,
    tac character varying(8),
    toll_interval_id text,
    toll_interval_sign character varying(64),
    trade_read_ciphertext character varying(16),
    trade_write_ciphertext character varying(16),
    trans_no character varying(8),
    vehicle_height integer,
    vehicle_length integer,
    vehicle_seat character varying(8),
    vehicle_sign character varying(4),
    vehicle_user_type smallint,
    vehicle_width integer,
    verify_code character varying(24)
);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_enter_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_opt2_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    entry_station_id smallint,
    entry_lane_id smallint,
    vehicle_class smallint,
    vehicle_type smallint,
    axle_count smallint,
    en_weight integer,
    trans_fee integer,
    media_type smallint,
    lane_type smallint,
    trans_type smallint,
    oper_id integer,
    shift smallint,
    grade_level smallint,
    terminal_no bigint,
    terminal_trans_no bigint,
    plate character varying(16),
    cid uuid
);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_ext; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_enter_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_ext_opt2_big_id_not_null NOT NULL,
    card_id character varying(20),
    electrical_percentage smallint,
    special_type smallint,
    tac character varying(8),
    vcount smallint,
    vehicle_sign character varying(4),
    vehicle_sign_id character varying(37)
);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_exit_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_opt2_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone,
    extime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    entry_station_id smallint,
    entry_lane_id smallint,
    exit_station_id smallint,
    exit_lane_id smallint,
    vehicle_class smallint,
    vehicle_type smallint,
    axle_count smallint,
    en_weight integer,
    ex_weight integer,
    fee integer,
    pay_fee integer,
    trans_fee integer,
    discount_fee integer,
    fee_mileage integer,
    fee_rate integer,
    media_type smallint,
    lane_type smallint,
    trans_type smallint,
    trans_pay_type smallint,
    oper_id integer,
    shift smallint,
    grade_level smallint,
    province_count smallint,
    prov_trans_count smallint,
    terminal_no bigint,
    terminal_trans_no bigint,
    plate character varying(16),
    en_axle_count smallint,
    obu_id integer,
    cid uuid
);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_ext; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_exit_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_ext_opt2_big_id_not_null NOT NULL,
    actual_fee_class smallint,
    electrical_percentage smallint,
    en_vehicle_class smallint,
    fee_board_play smallint,
    identification smallint,
    media_no character varying(16),
    no_card_count smallint,
    obu_sign smallint,
    obu_total_amount integer,
    obu_total_discount_amount integer,
    pay_card_id character varying(16),
    pay_type smallint,
    prov_fee integer,
    short_fee integer,
    short_fee_mileage integer,
    spc_rate_version character varying(11),
    special_type smallint,
    split_province jsonb,
    tac character varying(8),
    vehicle_sign character varying(4),
    vehicle_sign_id character varying(37)
);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_addcode_opt2_big_id_not_null NOT NULL,
    snapshottime timestamp(6) without time zone,
    receivedtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    lon integer,
    lat integer,
    device_ip integer,
    siteid smallint,
    gantry_id smallint,
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id smallint,
    laneid smallint,
    plate_color smallint,
    plate_type smallint,
    plate_confidence smallint,
    car_brand smallint,
    car_color smallint,
    car_type smallint,
    direction smallint,
    gradelevel smallint,
    datasource smallint,
    cameratype smallint,
    plate character varying(16),
    datauuid uuid,
    snap_picture_path character varying(512)
);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_o_big_id_not_null NOT NULL,
    headcapturetime timestamp(6) without time zone,
    sidecapturetime timestamp(6) without time zone,
    tailcapturetime timestamp(6) without time zone,
    uploadtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    lon integer,
    lat integer,
    device_ip integer,
    siteid smallint,
    gantry_id smallint,
    plate_color smallint,
    tail_plate_color smallint,
    speed smallint,
    car_model_code smallint,
    car_class smallint,
    axle_count smallint,
    car_weight smallint,
    car_length smallint,
    car_height smallint,
    wheel_base smallint,
    wheel_count smallint,
    head_lane smallint,
    tail_lane smallint,
    side_lane smallint,
    head_direction smallint,
    side_direction smallint,
    datasource smallint,
    result_type smallint,
    cover smallint,
    env_state smallint,
    avg_authority smallint,
    first_authority smallint,
    grade_level smallint,
    plate character varying(16),
    tail_plate character varying(16),
    guid uuid,
    datauuid uuid,
    special_vehicle smallint,
    side_scene_type smallint,
    head_scene_type smallint,
    head_image character varying(256),
    plate_image character varying(256),
    side_image character varying(256)
);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_ext; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_e_big_id_not_null NOT NULL,
    extend_attribute jsonb,
    attached jsonb,
    plate_image_width smallint,
    plate_image_height smallint,
    head_image_width smallint,
    head_image_height smallint,
    side_image_width smallint,
    side_image_height smallint
);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_stationcapture_addco_big_id_not_null1 NOT NULL,
    snapshottime timestamp(6) without time zone,
    receivedtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    toll_id smallint,
    org_id integer,
    device_ip integer,
    siteid smallint,
    laneid smallint,
    plate_color smallint,
    plate_type smallint,
    plate_confidence smallint,
    car_brand smallint,
    car_color smallint,
    car_type smallint,
    cardirection smallint,
    maindirection smallint,
    datasource smallint,
    cameratype smallint,
    gradelevel smallint,
    plate character varying(16),
    datauuid uuid,
    snap_picture_path character varying(512)
);


--
-- Name: ods_szdn_gantry; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_gantry (
    id character varying(50) NOT NULL,
    gantry_code character varying(256),
    gantry_name character varying(1020),
    road_code character varying(40),
    section_code character varying(200),
    toll_code character varying(200),
    org_code character varying(1020),
    hex_code character varying(400),
    direction character varying(4),
    pile_no character varying(200),
    lon character varying(1020),
    lat character varying(1020),
    remark character varying(1020),
    is_virtual character varying(4),
    mileage character varying(1020),
    boundary_gantry_type character varying(4),
    gantry_type character varying(4),
    city_code character varying(1020),
    district_name character varying(1020),
    belong_group character varying(4),
    gantry_code_merge character varying(256),
    gantry_name_alias character varying(1020)
);


--
-- Name: COLUMN ods_szdn_gantry.id; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.id IS '主键';


--
-- Name: COLUMN ods_szdn_gantry.gantry_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.gantry_code IS '门架编号（分离）';


--
-- Name: COLUMN ods_szdn_gantry.gantry_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.gantry_name IS '门架名称';


--
-- Name: COLUMN ods_szdn_gantry.road_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.road_code IS '所属路线编码';


--
-- Name: COLUMN ods_szdn_gantry.section_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.section_code IS '所属路段编码';


--
-- Name: COLUMN ods_szdn_gantry.toll_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.toll_code IS '所属收费站编码';


--
-- Name: COLUMN ods_szdn_gantry.org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.org_code IS '所属管理中心机构编码';


--
-- Name: COLUMN ods_szdn_gantry.hex_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.hex_code IS '门架二进制编号';


--
-- Name: COLUMN ods_szdn_gantry.direction; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.direction IS '方向（0: 上行，1: 下行）';


--
-- Name: COLUMN ods_szdn_gantry.pile_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_gantry.lon; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.lon IS '经度';


--
-- Name: COLUMN ods_szdn_gantry.lat; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.lat IS '纬度';


--
-- Name: COLUMN ods_szdn_gantry.remark; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.remark IS '备注';


--
-- Name: COLUMN ods_szdn_gantry.is_virtual; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.is_virtual IS '是否虚门架（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_gantry.mileage; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.mileage IS '里程';


--
-- Name: COLUMN ods_szdn_gantry.boundary_gantry_type; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.boundary_gantry_type IS '边界门架类型（0：边界入口门架，1：边界出口门架）';


--
-- Name: COLUMN ods_szdn_gantry.gantry_type; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.gantry_type IS '门架类型（0：收费门架，1：交调门架）';


--
-- Name: COLUMN ods_szdn_gantry.city_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.city_code IS '城市编码';


--
-- Name: COLUMN ods_szdn_gantry.district_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.district_name IS '行政区名称';


--
-- Name: COLUMN ods_szdn_gantry.belong_group; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.belong_group IS '是否属于集团，0：否；1：是';


--
-- Name: COLUMN ods_szdn_gantry.gantry_code_merge; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.gantry_code_merge IS '门架编号';


--
-- Name: COLUMN ods_szdn_gantry.gantry_name_alias; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry.gantry_name_alias IS '门架别名';


--
-- Name: ods_szdn_gantry_ip; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_gantry_ip (
    id bigint NOT NULL,
    gantry_code character varying(64) NOT NULL,
    gantry_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64),
    type character varying(10)
);


--
-- Name: COLUMN ods_szdn_gantry_ip.id; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.id IS '主键';


--
-- Name: COLUMN ods_szdn_gantry_ip.gantry_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.gantry_code IS '门架编号';


--
-- Name: COLUMN ods_szdn_gantry_ip.gantry_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.gantry_name IS '门架名称';


--
-- Name: COLUMN ods_szdn_gantry_ip.org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.org_code IS '机构编码';


--
-- Name: COLUMN ods_szdn_gantry_ip.ip; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.ip IS '设备ip';


--
-- Name: COLUMN ods_szdn_gantry_ip.type; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_gantry_ip.type IS '类型1是省界门架';


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructure; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_province_border_vehicle_weight_newstructure (
    big_id bigint CONSTRAINT ods_szdn_province_border_vehicle_weight_newstru_big_id_not_null NOT NULL,
    datauuid uuid,
    check_time timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    site_id smallint,
    location_id integer,
    lane_no smallint,
    plate_color smallint,
    plate_type smallint,
    vehicle_color smallint,
    vehicle_type smallint,
    vehicle_speed smallint,
    is_overweight boolean,
    axle_num smallint,
    over_weight integer,
    vehicle_weight integer,
    limit_weight integer,
    axle_model smallint,
    load_rate smallint,
    grade_level smallint,
    data_source smallint,
    data_type smallint,
    plate character varying(16),
    axle_weights_bin bytea,
    weighing_images jsonb
);


--
-- Name: ods_szdn_section; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_section (
    id character varying(50) NOT NULL,
    road_code character varying(1020),
    road_name character varying(1020),
    section_code character varying(1020),
    section_name character varying(1020),
    start_pile_no double precision,
    end_pile_no double precision,
    org_code character varying(200),
    org_name character varying(1020),
    org_level_code character varying(200),
    org_category character varying(200),
    mileage double precision,
    open_date timestamp(0) without time zone
);


--
-- Name: COLUMN ods_szdn_section.id; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.id IS '主键';


--
-- Name: COLUMN ods_szdn_section.road_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.road_code IS '路线编码';


--
-- Name: COLUMN ods_szdn_section.road_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.road_name IS '路线名称';


--
-- Name: COLUMN ods_szdn_section.section_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.section_code IS '路段编码';


--
-- Name: COLUMN ods_szdn_section.section_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.section_name IS '路段名称';


--
-- Name: COLUMN ods_szdn_section.start_pile_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.start_pile_no IS '起点桩号';


--
-- Name: COLUMN ods_szdn_section.end_pile_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.end_pile_no IS '终点桩号';


--
-- Name: COLUMN ods_szdn_section.org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.org_code IS '机构代码';


--
-- Name: COLUMN ods_szdn_section.org_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.org_name IS '机构名称';


--
-- Name: COLUMN ods_szdn_section.org_level_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.org_level_code IS '层级代码';


--
-- Name: COLUMN ods_szdn_section.org_category; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.org_category IS '机构分类';


--
-- Name: COLUMN ods_szdn_section.mileage; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.mileage IS '里程';


--
-- Name: COLUMN ods_szdn_section.open_date; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_section.open_date IS '通车日期';


--
-- Name: ods_szdn_service; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_service (
    id integer NOT NULL,
    road_code character varying(11),
    id_card character varying(30),
    service_code character varying(30),
    service_name character varying(50),
    pile_no character varying(10),
    direction character(1),
    org_name character varying(50),
    org_code character varying(100),
    longitude character varying(50) DEFAULT NULL::character varying,
    latitude character varying(50) DEFAULT NULL::character varying,
    business_date timestamp(6) without time zone,
    parking_num integer,
    section_code character varying(255),
    section_name character varying(255),
    city_code character varying(255),
    district_name character varying(255),
    has_cross character(1),
    is_certain character(1),
    in_monitor_resource text,
    out_monitor_resource text,
    out_square_monitor_resource text,
    in_square_monitor_resource text,
    charge_num integer,
    food_service character(1),
    stay_service character(1),
    automobile_service character(1),
    supermarket_service character(1),
    gas_service character(1),
    wc_service character(1),
    contact character varying(255),
    company character varying(255),
    gas_contact character varying(255),
    parent_company character varying(255),
    service_alias_name character varying(255)
);


--
-- Name: COLUMN ods_szdn_service.id; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.id IS '主键';


--
-- Name: COLUMN ods_szdn_service.road_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.road_code IS '路线编号';


--
-- Name: COLUMN ods_szdn_service.id_card; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.id_card IS '服务区业务唯一编号';


--
-- Name: COLUMN ods_szdn_service.service_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.service_code IS '服务区编码';


--
-- Name: COLUMN ods_szdn_service.service_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.service_name IS '服务区名称';


--
-- Name: COLUMN ods_szdn_service.pile_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_service.direction; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.direction IS '方向（1：上行，2：下行）';


--
-- Name: COLUMN ods_szdn_service.org_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.org_name IS '机构名称（管理中心）';


--
-- Name: COLUMN ods_szdn_service.org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.org_code IS '机构编码（管理中心）';


--
-- Name: COLUMN ods_szdn_service.longitude; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.longitude IS '经度';


--
-- Name: COLUMN ods_szdn_service.latitude; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.latitude IS '纬度';


--
-- Name: COLUMN ods_szdn_service.business_date; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.business_date IS '营业日期';


--
-- Name: COLUMN ods_szdn_service.parking_num; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.parking_num IS '车位数';


--
-- Name: COLUMN ods_szdn_service.section_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.section_code IS '所属路段';


--
-- Name: COLUMN ods_szdn_service.section_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.section_name IS '所属路段名称';


--
-- Name: COLUMN ods_szdn_service.city_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.city_code IS '城市编码';


--
-- Name: COLUMN ods_szdn_service.district_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.district_name IS '行政区名称';


--
-- Name: COLUMN ods_szdn_service.has_cross; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.has_cross IS '是否设置了卡口';


--
-- Name: COLUMN ods_szdn_service.is_certain; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.is_certain IS '是否确定数据';


--
-- Name: COLUMN ods_szdn_service.in_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.in_monitor_resource IS '入口监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.out_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.out_monitor_resource IS '出口监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.out_square_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.out_square_monitor_resource IS '外广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.in_square_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.in_square_monitor_resource IS '内广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.charge_num; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.charge_num IS '充电桩数';


--
-- Name: COLUMN ods_szdn_service.food_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.food_service IS '是否餐饮服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.stay_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.stay_service IS '是否提供住宿服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.automobile_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.automobile_service IS '是否提供汽修服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.supermarket_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.supermarket_service IS '是否提供超市服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.gas_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.gas_service IS '是否提供加油服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.wc_service; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.wc_service IS '是否提供厕所服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.contact; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.contact IS '联系方式';


--
-- Name: COLUMN ods_szdn_service.company; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.company IS '单位';


--
-- Name: COLUMN ods_szdn_service.gas_contact; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.gas_contact IS '加油站联系方式';


--
-- Name: COLUMN ods_szdn_service.parent_company; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.parent_company IS '上级单位';


--
-- Name: COLUMN ods_szdn_service.service_alias_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_service.service_alias_name IS '服务区别名';


--
-- Name: ods_szdn_toll; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_toll (
    id character varying(50) NOT NULL,
    road_code character varying(40),
    id_card character varying(256),
    toll_code character varying(200),
    toll_name character varying(1020),
    pile_no character varying(200),
    org_name character varying(1020),
    hex_code character varying(200),
    state_code character varying(200),
    org_code character varying(400),
    longitude character varying(200),
    latitude character varying(200),
    open_date timestamp(0) without time zone,
    toll_alias_name character varying(1020),
    in_monitor_resource text,
    lane_monitor_resource text,
    square_monitor_resource text,
    dynamic_monitor_resource text,
    toll_code_merge character varying(200),
    state_code_merge character varying(200),
    toll_name_merge character varying(1020),
    section_code character varying(1020),
    toll_org_code character varying(200),
    is_access character(1)
);


--
-- Name: COLUMN ods_szdn_toll.id; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.id IS '主键';


--
-- Name: COLUMN ods_szdn_toll.road_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.road_code IS '路线编号';


--
-- Name: COLUMN ods_szdn_toll.id_card; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.id_card IS '收费站业务唯一编码';


--
-- Name: COLUMN ods_szdn_toll.toll_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_code IS '收费站编号（内部）';


--
-- Name: COLUMN ods_szdn_toll.toll_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_name IS '收费站名称（内部）';


--
-- Name: COLUMN ods_szdn_toll.pile_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_toll.org_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.org_name IS '所属机构名称';


--
-- Name: COLUMN ods_szdn_toll.hex_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.hex_code IS '收费站HEX编码';


--
-- Name: COLUMN ods_szdn_toll.state_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.state_code IS '国网编号（内部）';


--
-- Name: COLUMN ods_szdn_toll.org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.org_code IS '机构编码';


--
-- Name: COLUMN ods_szdn_toll.longitude; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.longitude IS '经度';


--
-- Name: COLUMN ods_szdn_toll.latitude; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.latitude IS '纬度';


--
-- Name: COLUMN ods_szdn_toll.open_date; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.open_date IS '开通日期';


--
-- Name: COLUMN ods_szdn_toll.toll_alias_name; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_alias_name IS '收费站别名';


--
-- Name: COLUMN ods_szdn_toll.in_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.in_monitor_resource IS '入口治超监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.lane_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.lane_monitor_resource IS '车道抓拍监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.square_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.square_monitor_resource IS '广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.dynamic_monitor_resource; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.dynamic_monitor_resource IS '动环监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.toll_code_merge; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_code_merge IS '收费站编号';


--
-- Name: COLUMN ods_szdn_toll.state_code_merge; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.state_code_merge IS '国网编号';


--
-- Name: COLUMN ods_szdn_toll.toll_name_merge; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_name_merge IS '收费站名称';


--
-- Name: COLUMN ods_szdn_toll.section_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.section_code IS '所属路段编码';


--
-- Name: COLUMN ods_szdn_toll.toll_org_code; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.toll_org_code IS '收费站对应机构编码';


--
-- Name: COLUMN ods_szdn_toll.is_access; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.ods_szdn_toll.is_access IS '流水是否接入';


--
-- Name: ods_szdn_toll_station_ip; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.ods_szdn_toll_station_ip (
    id bigint NOT NULL,
    toll_code character varying(64) NOT NULL,
    toll_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64)
);


--
-- Name: opt2_code_map; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.opt2_code_map (
    domain text NOT NULL,
    raw_value text NOT NULL,
    code smallint NOT NULL,
    note text
);


--
-- Name: zdata_location_dict; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.zdata_location_dict (
    id integer DEFAULT nextval('jl_data01.zdata_location_dict_id_seq'::regclass) NOT NULL,
    type character varying(64) NOT NULL,
    name character varying(128),
    raw_code character varying(128) NOT NULL,
    standard_code character varying(128),
    roadcode character varying(128),
    roadname character varying(128),
    sectioncode character varying(128),
    sectionname character varying(128),
    tollcode character varying(128),
    tollname character varying(128),
    orgcode character varying(128),
    orgname character varying(128),
    created_at timestamp(6) without time zone DEFAULT public.pg_systimestamp(),
    updated_at timestamp(6) without time zone DEFAULT public.pg_systimestamp(),
    latitude numeric(20,17),
    longitude numeric(20,17),
    pile_no_k character varying(200),
    pile_no character varying(200),
    remark character varying(100),
    direction public.int1
);


--
-- Name: zdata_trail_cid_anchor; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.zdata_trail_cid_anchor (
    cid uuid NOT NULL,
    extime_anchor timestamp(6) without time zone NOT NULL,
    entime timestamp(6) without time zone,
    plate character varying(16),
    updated_at timestamp(6) without time zone
);


--
-- Name: zdata_trail_fitting; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.zdata_trail_fitting (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid bytea,
    version_no smallint DEFAULT 1 NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: COLUMN zdata_trail_fitting.cid; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.zdata_trail_fitting.cid IS '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey)，首次发布后冻结）';


--
-- Name: COLUMN zdata_trail_fitting.version_no; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.zdata_trail_fitting.version_no IS '轨迹版本号：首次发布=1，补点/回填每次 +1；重放不递增';


--
-- Name: COLUMN zdata_trail_fitting.updated_at; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.zdata_trail_fitting.updated_at IS '当前版本写入时间（version_no 递增时更新）';


--
-- Name: zdata_trail_fitting_patch; Type: TABLE; Schema: jl_identity; Owner: -
--

CREATE TABLE jl_identity.zdata_trail_fitting_patch (
    cid uuid NOT NULL,
    version_no integer NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    reason character varying(16) NOT NULL,
    added_points bytea NOT NULL,
    removed_count smallint NOT NULL,
    added_count smallint NOT NULL
);


--
-- Name: COLUMN zdata_trail_fitting_patch.reason; Type: COMMENT; Schema: jl_identity; Owner: -
--

COMMENT ON COLUMN jl_identity.zdata_trail_fitting_patch.reason IS 'LATE_POINT / BACKFILL；REPLAY 不产版本';


--
-- Name: dim_gantry dim_gantry_gantry_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_gantry
    ADD CONSTRAINT dim_gantry_gantry_code_key UNIQUE (gantry_code);


--
-- Name: dim_gantry dim_gantry_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_gantry
    ADD CONSTRAINT dim_gantry_pkey PRIMARY KEY (gantry_id);


--
-- Name: dim_location dim_location_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_location
    ADD CONSTRAINT dim_location_pkey PRIMARY KEY (location_id);


--
-- Name: dim_obu dim_obu_obu_sn_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_obu
    ADD CONSTRAINT dim_obu_obu_sn_key UNIQUE (obu_sn);


--
-- Name: dim_obu dim_obu_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_obu
    ADD CONSTRAINT dim_obu_pkey PRIMARY KEY (obu_id);


--
-- Name: dim_org dim_org_org_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_org
    ADD CONSTRAINT dim_org_org_code_key UNIQUE (org_code);


--
-- Name: dim_org dim_org_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_org
    ADD CONSTRAINT dim_org_pkey PRIMARY KEY (org_id);


--
-- Name: dim_plate_color dim_plate_color_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_plate_color
    ADD CONSTRAINT dim_plate_color_pkey PRIMARY KEY (dict_type, code);


--
-- Name: dim_road dim_road_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_road
    ADD CONSTRAINT dim_road_pkey PRIMARY KEY (road_id);


--
-- Name: dim_road dim_road_road_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_road
    ADD CONSTRAINT dim_road_road_code_key UNIQUE (road_code);


--
-- Name: dim_section dim_section_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_section
    ADD CONSTRAINT dim_section_pkey PRIMARY KEY (section_id);


--
-- Name: dim_section dim_section_section_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_section
    ADD CONSTRAINT dim_section_section_code_key UNIQUE (section_code);


--
-- Name: dim_service_area dim_service_area_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_service_area
    ADD CONSTRAINT dim_service_area_pkey PRIMARY KEY (service_id);


--
-- Name: dim_service_area dim_service_area_service_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_service_area
    ADD CONSTRAINT dim_service_area_service_code_key UNIQUE (service_code);


--
-- Name: dim_toll dim_toll_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_toll
    ADD CONSTRAINT dim_toll_pkey PRIMARY KEY (toll_id);


--
-- Name: dim_toll dim_toll_toll_code_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.dim_toll
    ADD CONSTRAINT dim_toll_toll_code_key UNIQUE (toll_code);


--
-- Name: ods_cxzt_fwqclls ods_cxzt_fwqclls_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_cxzt_fwqclls
    ADD CONSTRAINT ods_cxzt_fwqclls_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_records_01_ext ods_lwzxsfsj_fee_records_01_ext_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_records_01_ext
    ADD CONSTRAINT ods_lwzxsfsj_fee_records_01_ext_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_records_01 ods_lwzxsfsj_fee_records_01_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_records_01
    ADD CONSTRAINT ods_lwzxsfsj_fee_records_01_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_ext ods_lwzxsfsj_fee_station_enter_01_ext_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_station_enter_01_ext
    ADD CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_ext_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01 ods_lwzxsfsj_fee_station_enter_01_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_station_enter_01
    ADD CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_ext ods_lwzxsfsj_fee_station_exit_01_ext_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_station_exit_01_ext
    ADD CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_ext_pkey PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01 ods_lwzxsfsj_fee_station_exit_01_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_lwzxsfsj_fee_station_exit_01
    ADD CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_pkey PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode ods_rt_szdn_snapshot_flow_addcode_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_rt_szdn_snapshot_flow_addcode
    ADD CONSTRAINT ods_rt_szdn_snapshot_flow_addcode_pkey PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_ext ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext
    ADD CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_pkey PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode ods_rt_szdn_snapshot_flow_provcapture_addcode_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode
    ADD CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_pkey PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode ods_rt_szdn_snapshot_flow_stationcapture_addcode_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode
    ADD CONSTRAINT ods_rt_szdn_snapshot_flow_stationcapture_addcode_pkey PRIMARY KEY (big_id);


--
-- Name: ods_szdn_gantry_ip ods_szdn_gantry_ip_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_gantry_ip
    ADD CONSTRAINT ods_szdn_gantry_ip_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_gantry ods_szdn_gantry_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_gantry
    ADD CONSTRAINT ods_szdn_gantry_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructure ods_szdn_province_border_vehicle_weight_newstructure_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_province_border_vehicle_weight_newstructure
    ADD CONSTRAINT ods_szdn_province_border_vehicle_weight_newstructure_pkey PRIMARY KEY (big_id);


--
-- Name: ods_szdn_section ods_szdn_section_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_section
    ADD CONSTRAINT ods_szdn_section_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_service ods_szdn_service_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_service
    ADD CONSTRAINT ods_szdn_service_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_toll ods_szdn_toll_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_toll
    ADD CONSTRAINT ods_szdn_toll_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_toll_station_ip ods_szdn_toll_station_ip_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.ods_szdn_toll_station_ip
    ADD CONSTRAINT ods_szdn_toll_station_ip_pkey PRIMARY KEY (id);


--
-- Name: opt2_code_map opt2_code_map_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.opt2_code_map
    ADD CONSTRAINT opt2_code_map_pkey PRIMARY KEY (domain, raw_value);


--
-- Name: zdata_location_dict zdata_location_dict_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.zdata_location_dict
    ADD CONSTRAINT zdata_location_dict_pkey PRIMARY KEY (id);


--
-- Name: zdata_trail_cid_anchor zdata_trail_cid_anchor_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.zdata_trail_cid_anchor
    ADD CONSTRAINT zdata_trail_cid_anchor_pkey PRIMARY KEY (cid);


--
-- Name: zdata_trail_fitting zdata_trail_fitting_cid_extime_key; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.zdata_trail_fitting
    ADD CONSTRAINT zdata_trail_fitting_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_patch zdata_trail_fitting_patch_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.zdata_trail_fitting_patch
    ADD CONSTRAINT zdata_trail_fitting_patch_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting zdata_trail_fitting_pkey; Type: CONSTRAINT; Schema: jl_identity; Owner: -
--

ALTER TABLE ONLY jl_identity.zdata_trail_fitting
    ADD CONSTRAINT zdata_trail_fitting_pkey PRIMARY KEY (big_id, extime);


--
-- Name: dim_location_location_code_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX dim_location_location_code_idx ON jl_identity.dim_location USING btree (location_code);


--
-- Name: dim_location_name_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX dim_location_name_idx ON jl_identity.dim_location USING btree (name);


--
-- Name: ods_cxzt_fwqclls_crosstime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_cxzt_fwqclls_crosstime_idx ON jl_identity.ods_cxzt_fwqclls USING btree (crosstime);


--
-- Name: ods_cxzt_fwqclls_datauuid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_cxzt_fwqclls_datauuid_idx ON jl_identity.ods_cxzt_fwqclls USING btree (datauuid);


--
-- Name: ods_cxzt_fwqclls_datauuid_idx1; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_cxzt_fwqclls_datauuid_idx1 ON jl_identity.ods_cxzt_fwqclls USING btree (datauuid) WHERE (datauuid IS NOT NULL);


--
-- Name: ods_cxzt_fwqclls_plate_crosstime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_cxzt_fwqclls_plate_crosstime_idx ON jl_identity.ods_cxzt_fwqclls USING btree (plate, crosstime);


--
-- Name: ods_lwzxsfsj_fee_records_01_cid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_lwzxsfsj_fee_records_01_cid_idx ON jl_identity.ods_lwzxsfsj_fee_records_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: ods_lwzxsfsj_fee_records_01_plate_transtime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_lwzxsfsj_fee_records_01_plate_transtime_idx ON jl_identity.ods_lwzxsfsj_fee_records_01 USING btree (plate, transtime);


--
-- Name: ods_lwzxsfsj_fee_records_01_transtime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_lwzxsfsj_fee_records_01_transtime_idx ON jl_identity.ods_lwzxsfsj_fee_records_01 USING btree (transtime);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_cid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_lwzxsfsj_fee_station_enter_01_cid_idx ON jl_identity.ods_lwzxsfsj_fee_station_enter_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_entime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_lwzxsfsj_fee_station_enter_01_entime_idx ON jl_identity.ods_lwzxsfsj_fee_station_enter_01 USING btree (entime);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_cid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_lwzxsfsj_fee_station_exit_01_cid_idx ON jl_identity.ods_lwzxsfsj_fee_station_exit_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_extime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_lwzxsfsj_fee_station_exit_01_extime_idx ON jl_identity.ods_lwzxsfsj_fee_station_exit_01 USING btree (extime);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_datauuid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_rt_szdn_snapshot_flow_addcode_datauuid_idx ON jl_identity.ods_rt_szdn_snapshot_flow_addcode USING btree (datauuid);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_plate_snapshottime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_rt_szdn_snapshot_flow_addcode_plate_snapshottime_idx ON jl_identity.ods_rt_szdn_snapshot_flow_addcode USING btree (plate, snapshottime);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_snapshottime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_rt_szdn_snapshot_flow_addcode_snapshottime_idx ON jl_identity.ods_rt_szdn_snapshot_flow_addcode USING brin (snapshottime) WITH (pages_per_range='32');


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addco_headcapturetime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_rt_szdn_snapshot_flow_provcapture_addco_headcapturetime_idx ON jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode USING btree (headcapturetime);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_datauuid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_rt_szdn_snapshot_flow_provcapture_addcode_datauuid_idx ON jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode USING btree (datauuid);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addco_snapshottime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_rt_szdn_snapshot_flow_stationcapture_addco_snapshottime_idx ON jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode USING btree (snapshottime);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_datauuid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_rt_szdn_snapshot_flow_stationcapture_addcode_datauuid_idx ON jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode USING btree (datauuid);


--
-- Name: ods_szdn_province_border_vehicle_weight_ne_plate_check_time_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_szdn_province_border_vehicle_weight_ne_plate_check_time_idx ON jl_identity.ods_szdn_province_border_vehicle_weight_newstructure USING btree (plate, check_time);


--
-- Name: ods_szdn_province_border_vehicle_weight_newstruc_check_time_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX ods_szdn_province_border_vehicle_weight_newstruc_check_time_idx ON jl_identity.ods_szdn_province_border_vehicle_weight_newstructure USING btree (check_time);


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructu_datauuid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX ods_szdn_province_border_vehicle_weight_newstructu_datauuid_idx ON jl_identity.ods_szdn_province_border_vehicle_weight_newstructure USING btree (datauuid);


--
-- Name: opt2_code_map_domain_code_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE UNIQUE INDEX opt2_code_map_domain_code_idx ON jl_identity.opt2_code_map USING btree (domain, code);


--
-- Name: zdata_trail_fitting_cid_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX zdata_trail_fitting_cid_idx ON jl_identity.zdata_trail_fitting USING btree (cid);


--
-- Name: zdata_trail_fitting_extime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX zdata_trail_fitting_extime_idx ON jl_identity.zdata_trail_fitting USING btree (extime);


--
-- Name: zdata_trail_fitting_plate_extime_idx; Type: INDEX; Schema: jl_identity; Owner: -
--

CREATE INDEX zdata_trail_fitting_plate_extime_idx ON jl_identity.zdata_trail_fitting USING btree (plate, extime);


--
-- PostgreSQL database dump complete
--


