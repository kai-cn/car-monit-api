package com.ruoyi.vehicle.flink;

import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import redis.clients.jedis.Jedis;
import java.util.Collections;

public class RedisLiveTrailSink extends RichSinkFunction<String> {
    private final String host,password;private final int port,db;private transient Jedis jedis;
    private static final String LUA="local old=redis.call('GET',KEYS[1]); if old then local ok,a=pcall(cjson.decode,old); local ok2,b=pcall(cjson.decode,ARGV[1]); if ok and ok2 and tonumber(a.versionNo or 0)>=tonumber(b.versionNo or 0) then return 0 end end; redis.call('SETEX',KEYS[1],ARGV[2],ARGV[1]); return 1";
    public RedisLiveTrailSink(String host,int port,String password,int db){this.host=host;this.port=port;this.password=password;this.db=db;}
    @Override public void open(Configuration c){jedis=new Jedis(host,port,3000);if(password!=null&&!password.isEmpty())jedis.auth(password);if(db>0)jedis.select(db);}
    @Override public void invoke(String json,Context c){try{
        com.fasterxml.jackson.databind.JsonNode n=new com.fasterxml.jackson.databind.ObjectMapper().readTree(json);
        String plate=n.path("events").isArray()&&n.path("events").size()>0?n.path("events").get(0).path("plateKey").asText("unknown"):"unknown";
        jedis.eval(LUA,Collections.singletonList("trail:live:plate:"+plate+":active"),java.util.Arrays.asList(json,"604800"));
    }catch(Exception e){throw new RuntimeException("Redis live-trail write failed",e);}}
    @Override public void close(){if(jedis!=null)jedis.close();}
}