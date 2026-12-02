package com.ruoyi.vehicle.flink;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.util.ArrayList;
import java.util.List;

/** Idempotent JDBC quarantine for messages that cannot be parsed into TrafficEvent. */
public class RawQuarantineSink extends RichSinkFunction<String>{
 private final String url,user,password,driver;private transient Connection connection;private transient PreparedStatement statement;private transient List<String>batch;
 public RawQuarantineSink(String url,String user,String password,String driver){this.url=url;this.user=user;this.password=password;this.driver=driver;}
 @Override public void open(Configuration parameters)throws Exception{Class.forName(driver);connection=DriverManager.getConnection(url,user,password);connection.setAutoCommit(false);statement=connection.prepareStatement("INSERT INTO jl_data01.iot_traffic_raw_message_quarantine(message_hash,raw_payload,reason) VALUES(?,?,?) ON CONFLICT(message_hash) DO NOTHING");batch=new ArrayList<String>();}
 @Override public void invoke(String raw,Context context)throws Exception{if(raw==null)return;batch.add(raw);if(batch.size()>=500)flush();}
 private synchronized void flush()throws Exception{if(batch==null||batch.isEmpty())return;try{for(String raw:batch){statement.setString(1,sha256(raw));statement.setString(2,raw);statement.setString(3,"PARSE_INVALID_OR_REQUIRED_FIELDS_MISSING");statement.addBatch();}statement.executeBatch();connection.commit();batch.clear();}catch(Exception e){connection.rollback();throw e;}}
 private static String sha256(String s)throws Exception{byte[]b=MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8));StringBuilder out=new StringBuilder();for(byte v:b)out.append(String.format("%02x",v&0xff));return out.toString();}
 @Override public void snapshotState(org.apache.flink.runtime.state.FunctionSnapshotContext context)throws Exception{flush();}
 @Override public void close()throws Exception{try{flush();}finally{if(statement!=null)statement.close();if(connection!=null)connection.close();}}
}
