package com.ruoyi.vehicle.flink;
import org.apache.flink.configuration.Configuration;import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;import java.sql.*;
/** Compatibility latest-row sink; immutable history is written separately by GaussDbTrailVersionSink. */
public class GaussDbTrailSink extends RichSinkFunction<TrailRecord>{
 private final String url,user,password,driver;private transient Connection c;private transient PreparedStatement update,insert;
 public GaussDbTrailSink(String url,String user,String password,String driver){this.url=url;this.user=user;this.password=password;this.driver=driver;}
 @Override public void open(Configuration p)throws Exception{Class.forName(driver);c=DriverManager.getConnection(url,user,password);c.setAutoCommit(false);
  String set="enaxlecount=?,entime=?,entolllaneid=?,entollstationid=?,entollstationname=?,envehicleclass=?,envehicleid=?,envehicletype=?,enweight=?,extime=?,extolllaneid=?,extollstationid=?,extollstationname=?,exvehicleclass=?,exvehicleid=?,exvehicletype=?,exweight=?,trailpoints=?,trailtype=?";
  update=c.prepareStatement("UPDATE jl_data01.zdata_trail_fitting SET "+set+" WHERE cid=? AND extime=?");
  insert=c.prepareStatement("INSERT INTO jl_data01.zdata_trail_fitting(cid,enaxlecount,entime,entolllaneid,entollstationid,entollstationname,envehicleclass,envehicleid,envehicletype,enweight,extime,extolllaneid,extollstationid,extollstationname,exvehicleclass,exvehicleid,exvehicletype,exweight,trailpoints,trailtype) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)");
 }
 @Override public void invoke(TrailRecord r,Context ctx)throws Exception{try{bind(update,r,false);int n=update.executeUpdate();if(n==0){bind(insert,r,true);insert.executeUpdate();}c.commit();}catch(Exception e){c.rollback();throw e;}}
 private void bind(PreparedStatement p,TrailRecord r,boolean withCid)throws Exception{int i=1;if(withCid)p.setString(i++,r.cid);
  p.setObject(i++,r.enaxlecount);p.setTimestamp(i++,ts(r.entime));p.setString(i++,r.entolllaneid);p.setString(i++,r.entollstationid);p.setString(i++,r.entollstationname);p.setObject(i++,r.envehicleclass);p.setString(i++,r.envehicleid);p.setObject(i++,r.envehicletype);p.setObject(i++,r.enweight);
  p.setTimestamp(i++,ts(r.extime));p.setString(i++,r.extolllaneid);p.setString(i++,r.extollstationid);p.setString(i++,r.extollstationname);p.setObject(i++,r.exvehicleclass);p.setString(i++,r.exvehicleid);p.setObject(i++,r.exvehicletype);p.setObject(i++,r.exweight);p.setArray(i++,c.createArrayOf("text",r.trailpoints.toArray(new String[r.trailpoints.size()])));p.setObject(i++,r.trailtype);
  if(!withCid){p.setString(i++,r.cid);p.setTimestamp(i,ts(r.extime));}
 }
 private Timestamp ts(String s){if(s==null)return null;try{return Timestamp.from(java.time.Instant.parse(s));}catch(Exception e){try{return Timestamp.from(java.time.OffsetDateTime.parse(s).toInstant());}catch(Exception x){return Timestamp.valueOf(s.replace('T',' ').substring(0,Math.min(19,s.length())));}}}
 @Override public void close()throws Exception{if(update!=null)update.close();if(insert!=null)insert.close();if(c!=null)c.close();}
}