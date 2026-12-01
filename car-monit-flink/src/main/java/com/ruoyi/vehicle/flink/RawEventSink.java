package com.ruoyi.vehicle.flink;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.checkpoint.CheckpointedFunction;
import org.apache.flink.runtime.state.FunctionInitializationContext;
import org.apache.flink.runtime.state.FunctionSnapshotContext;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import java.sql.*;
import java.time.Instant;
import java.time.ZoneId;
import java.time.LocalDate;

/** Idempotent raw-event landing sink. Flushes before Flink checkpoints complete. */
public class RawEventSink extends RichSinkFunction<TrafficEvent> implements CheckpointedFunction {
 private transient Connection connection;private transient PreparedStatement statement;private transient int count;
 private final String url,user,password,driver;
 public RawEventSink(String url,String user,String password,String driver){this.url=url;this.user=user;this.password=password;this.driver=driver;}
 @Override public void open(Configuration c)throws Exception{
  Class.forName(driver);connection=DriverManager.getConnection(url,user,password);connection.setAutoCommit(false);
  statement=connection.prepareStatement("INSERT INTO jl_data01.iot_traffic_raw_event(event_day,event_id,source_system,source_type,source_table,source_key,plate_key,event_time,raw_payload) VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(event_day,event_id) DO NOTHING");
 }
 @Override public void invoke(TrafficEvent e,Context c)throws Exception{
  LocalDate day=Instant.ofEpochMilli(e.eventTimeMillis).atZone(ZoneId.of("Asia/Shanghai")).toLocalDate();
  statement.setDate(1,Date.valueOf(day));statement.setString(2,e.eventId);statement.setString(3,e.sourceSystem);
  statement.setString(4,e.stateType);statement.setString(5,e.sourceTable);statement.setString(6,e.sourceKey);
  statement.setString(7,e.plateKey);statement.setTimestamp(8,new Timestamp(e.eventTimeMillis));statement.setString(9,e.rawPayload);statement.addBatch();
  if(++count>=500)flush();
 }
 @Override public void initializeState(FunctionInitializationContext context)throws Exception {}
 @Override public void snapshotState(FunctionSnapshotContext context)throws Exception {flush();}
 private void flush()throws Exception{
  if(count==0)return;
  try{statement.executeBatch();connection.commit();count=0;}catch(Exception e){connection.rollback();throw e;}
 }
 @Override public void close()throws Exception{
  try{flush();}finally{if(statement!=null)statement.close();if(connection!=null)connection.close();}
 }
}