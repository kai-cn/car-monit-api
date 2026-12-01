package com.ruoyi.vehicle.flink;
import org.apache.commons.pool2.impl.GenericObjectPoolConfig;import redis.clients.jedis.HostAndPort;import redis.clients.jedis.Jedis;import redis.clients.jedis.JedisCluster;
import java.io.Closeable;import java.util.*;
/** Redis client wrapper for standalone and cluster topologies. */
public final class RedisAccess implements Closeable{
 private final Jedis single;private final JedisCluster cluster;
 private RedisAccess(Jedis single,JedisCluster cluster){this.single=single;this.cluster=cluster;}
 public static RedisAccess connect(String clusterNodes,String host,int port,String password,int database){
  if(clusterNodes!=null&&!clusterNodes.trim().isEmpty()){
   if(database!=0)throw new IllegalArgumentException("Redis Cluster only supports database 0");Set<HostAndPort>nodes=new HashSet<HostAndPort>();
   for(String token:clusterNodes.split(",")){String[]p=token.trim().split(":");if(p.length!=2)throw new IllegalArgumentException("Invalid REDIS_CLUSTER_NODES item: "+token);nodes.add(new HostAndPort(p[0],Integer.parseInt(p[1])));}
   return new RedisAccess(null,new JedisCluster(nodes,3000,3000,5,password==null||password.isEmpty()?null:password,new GenericObjectPoolConfig()));
  }
  Jedis jedis=new Jedis(host,port,3000);if(password!=null&&!password.isEmpty())jedis.auth(password);if(database>0)jedis.select(database);return new RedisAccess(jedis,null);
 }
 public String get(String key){return cluster!=null?cluster.get(key):single.get(key);}
 public Object eval(String script,List<String>keys,List<String>args){return cluster!=null?cluster.eval(script,keys,args):single.eval(script,keys,args);}
 @Override public void close(){try{if(cluster!=null)cluster.close();}catch(Exception ignored){}try{if(single!=null)single.close();}catch(Exception ignored){}}
}