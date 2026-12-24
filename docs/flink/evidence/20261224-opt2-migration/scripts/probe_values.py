#!/usr/bin/env python3
"""迁移前关键取值探针：车道号后缀、站码匹配、uuid 形态、hex big_id 样本等。"""
import collections
import re

import psycopg

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8")

with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    def q(sql):
        cur.execute(sql)
        return cur.fetchall()

    print("== lane suffix patterns ==")
    for tbl, col in [
        ("ods_lwzxsfsj_fee_station_enter_01", "entolllaneid"),
        ("ods_lwzxsfsj_fee_station_exit_01", "entolllaneid"),
        ("ods_lwzxsfsj_fee_station_exit_01", "extolllaneid"),
        ("zdata_trail_fitting", "entolllaneid"),
        ("zdata_trail_fitting", "extolllaneid"),
    ]:
        rows = q(f"select {col} from jl_data01.{tbl}")
        vals = [r[0] for r in rows]
        tails = collections.Counter((v[-2:] if v and len(v) >= 2 else v) for v in vals)
        print(tbl, col, "distinct", len(set(vals)), "top tails", tails.most_common(8))

    print("== station code formats ==")
    for tbl, col in [
        ("ods_lwzxsfsj_fee_station_enter_01", "entollstationid"),
        ("ods_lwzxsfsj_fee_station_exit_01", "entollstationid"),
        ("ods_lwzxsfsj_fee_station_exit_01", "extollstationid"),
        ("zdata_trail_fitting", "entollstationid"),
        ("zdata_trail_fitting", "extollstationid"),
        ("ods_szdn_toll", "toll_code"),
    ]:
        rows = q(f"select {col} from jl_data01.{tbl}")
        vals = [r[0] for r in rows if r[0] is not None]
        lens = collections.Counter(len(v) for v in vals)
        print(tbl, col, "distinct", len(set(vals)), "lens", lens.most_common(5), "sample", vals[:3])

    print("== toll hex match ==")
    print(q("""select count(*) filter (where t.hex_code is not null), count(*)
               from jl_data01.ods_lwzxsfsj_fee_records_01 f
               left join jl_data01.ods_szdn_toll t on t.hex_code = f.entollstationhex"""))
    print(q("select toll_code, toll_name, hex_code, state_code from jl_data01.ods_szdn_toll limit 3"))

    print("== uuid/guid formats ==")
    print("prov.guid", q("select guid from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode limit 3"))
    print("prov guid after_ pattern", q("""select count(*), count(*) filter (where guid ~ '^[0-9]{14}_[0-9a-fA-F]{32}$'),
        count(distinct substr(guid,16)) from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode"""))
    print("prov datauuid", q("select datauuid from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode limit 2"))
    print("addcode datauuid bad", q("""select count(*) filter (where datauuid is not null and datauuid !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') from jl_data01.ods_rt_szdn_snapshot_flow_addcode"""))
    print("weight datauuid sample", q("select datauuid from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure limit 2"))
    print("weight datauuid bad", q("""select count(*) filter (where datauuid !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure"""))
    print("outbox event_id bad", q("""select count(*) filter (where event_id !~ '^[0-9a-fA-F]{32}$') from jl_data01.search_sync_outbox"""))
    print("outbox id range", q("select min(id), max(id) from jl_data01.search_sync_outbox"))
    print("outbox event_time distinct", q("select event_time, count(*) from jl_data01.search_sync_outbox group by 1 order by 2 desc"))
    print("fee vehicleplate suffix bad", q("""select count(*) filter (where vehicleplate !~ '^.+_[0-9]+$') from jl_data01.ods_lwzxsfsj_fee_records_01"""))
    print("exit exvehicleid suffix bad", q("""select count(*) filter (where exvehicleid !~ '^.+_[0-9]+$') from jl_data01.ods_lwzxsfsj_fee_station_exit_01"""))
    print("enter identifyvehicleid suffix bad", q("""select count(*) filter (where identifyvehicleid !~ '^.+_[0-9]+$') from jl_data01.ods_lwzxsfsj_fee_station_enter_01"""))
    print("trail plates suffix", q("""select count(*) filter (where exvehicleid ~ '_[0-9]+$'), count(*) filter (where envehicleid ~ '_[0-9]+$') from jl_data01.zdata_trail_fitting"""))
    print("trail extime range", q("select min(extime), max(extime) from jl_data01.zdata_trail_fitting"))
    print("addcode 36 rows sample", q("select big_id, snapshottime, platenumber, gantrycode, datauuid from jl_data01.ods_rt_szdn_snapshot_flow_addcode where big_id !~ '^[0-9]+$' limit 3"))
    print("fee entollstationhex sample", q("select entollstationhex, count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 group by 1 order by 2 desc limit 5"))
    print("terminalno bad hex", q("""select count(*) filter (where terminalno !~ '^[0-9A-Fa-f]+$') from jl_data01.ods_lwzxsfsj_fee_station_enter_01"""),
          q("""select count(*) filter (where terminalno !~ '^[0-9A-Fa-f]+$') from jl_data01.ods_lwzxsfsj_fee_station_exit_01"""),
          q("""select max(length(terminalno)), max(length(terminaltransno)) from jl_data01.ods_lwzxsfsj_fee_station_enter_01"""))
    print("weight plateNo samples", q("select \"plateNo\", count(*) from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure group by 1 order by 2 desc limit 5"))
    print("weight axleArray sample", q("select \"axleArray\" from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure limit 1"))
    print("weight vehicleSpeed max", q("select min(\"vehicleSpeed\"), max(\"vehicleSpeed\") from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure"))
    print("weight datauuid match loc?", q("select count(*) from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure w join jl_data01.zdata_location_dict d on d.standard_code=w.datauuid"))
    print("fee obusn/obumac sample", q("select obusn, obumac from jl_data01.ods_lwzxsfsj_fee_records_01 limit 3"))
    print("fee entollstationhex vs toll_code prefix", q("select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 f join jl_data01.ods_szdn_toll t on upper(f.entollstationhex)=upper(t.toll_code)"))
    print("fee entolllaneid formats", q("select entolllaneid, count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 group by 1 order by 2 desc limit 6"))
    print("station orgcode/org_code", q("select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode s join jl_data01.ods_yhgl_v_base_org o on lpad(s.orgcode::text,9,'0')=o.org_code"))
    print("addcode org match lpad?", q("select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode a join jl_data01.ods_yhgl_v_base_org o on a.orgcode=o.org_code"))
    print("station tollcode match", q("select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode s join jl_data01.ods_szdn_toll t on s.tollcode=t.toll_code"))
    print("ods_szdn_service sample", q("select * from jl_data01.ods_szdn_service limit 2"))
    print("ods_szdn_gantry cols sample", q("select gantry_code, gantry_name, road_code, section_code, toll_code, org_code, hex_code, pile_no, longitude, latitude from jl_data01.ods_szdn_gantry limit 1"))
    print("ods_szdn_toll cols sample", q("select * from jl_data01.ods_szdn_toll limit 1"))
    print("ods_szdn_section sample", q("select * from jl_data01.ods_szdn_section limit 1"))
    print("ods_szdn_toll_station_ip sample", q("select * from jl_data01.ods_szdn_toll_station_ip limit 2"))
    print("ods_szdn_gantry_ip sample", q("select * from jl_data01.ods_szdn_gantry_ip limit 2"))
    print("ods_yhgl_v_base_org sample", q("select * from jl_data01.ods_yhgl_v_base_org limit 2"))
