package com.ruoyi.vehicle.flink;
import org.apache.flink.api.common.eventtime.*;import org.apache.flink.api.common.restartstrategy.RestartStrategies;import org.apache.flink.api.common.serialization.SimpleStringSchema;import org.apache.flink.api.common.time.Time;import org.apache.flink.contrib.streaming.state.RocksDBStateBackend;import org.apache.flink.streaming.api.CheckpointingMode;import org.apache.flink.streaming.api.datastream.*;import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;import org.apache.flink.streaming.api.functions.ProcessFunction;import org.apache.flink.streaming.connectors.kafka.FlinkKafkaConsumer;import org.apache.flink.streaming.connectors.kafka.FlinkKafkaProducer;import org.apache.flink.util.Collector;import org.apache.flink.util.OutputTag;import java.time.Duration;import java.util.Properties;
public class FlinkTrailJob{
 private static final OutputTag<String>PARSE_DLQ=new OutputTag<String>("trail-parse-dlq"){};private static final OutputTag<String>CORRECTION_DLQ=new OutputTag<String>("trail-correction-dlq"){};
 public static void main(String[]args)throws Exception{
  String brokers=req("KAFKA_BOOTSTRAP_SERVERS","localhost:9092"),topics=req("KAFKA_RAW_TOPICS",req("KAFKA_RAW_TOPIC","device-raw-data")),group=req("KAFKA_GROUP_ID","car-monit-flink-trail-v1"),dlq=req("KAFKA_DLQ_TOPIC","trail-invalid-dlq"),correctionDlq=req("KAFKA_CORRECTION_DLQ_TOPIC","trail-correction-dlq");
  String jdbc=req("GAUSSDB_JDBC_URL","jdbc:postgresql://localhost:5432/RuoYi"),dbUser=req("GAUSSDB_USERNAME",""),dbPass=req("GAUSSDB_PASSWORD",""),dbDriver=req("GAUSSDB_DRIVER","org.postgresql.Driver");
  String redisCluster=req("REDIS_CLUSTER_NODES",""),redisHost=req("REDIS_HOST","localhost"),redisPass=req("REDIS_PASSWORD","");int redisPort=Integer.parseInt(req("REDIS_PORT","6379")),redisDb=Integer.parseInt(req("REDIS_DATABASE","0"));String jobVersion=req("JOB_VERSION","car-monit-flink-1.0.0");
  String checkpoint=req("FLINK_CHECKPOINT_URI","");if(checkpoint.isEmpty())throw new IllegalArgumentException("FLINK_CHECKPOINT_URI must point to durable checkpoint storage");
  StreamExecutionEnvironment env=StreamExecutionEnvironment.getExecutionEnvironment();env.enableCheckpointing(60000,CheckpointingMode.EXACTLY_ONCE);env.getCheckpointConfig().setCheckpointTimeout(600000);env.getCheckpointConfig().setMinPauseBetweenCheckpoints(30000);env.getCheckpointConfig().setMaxConcurrentCheckpoints(1);
  env.getCheckpointConfig().enableExternalizedCheckpoints(org.apache.flink.streaming.api.environment.CheckpointConfig.ExternalizedCheckpointCleanup.RETAIN_ON_CANCELLATION);env.setStateBackend(new RocksDBStateBackend(checkpoint,true));env.setRestartStrategy(RestartStrategies.fixedDelayRestart(3,Time.seconds(10)));
  Properties cp=new Properties();cp.setProperty("bootstrap.servers",brokers);cp.setProperty("group.id",group);cp.setProperty("auto.offset.reset","earliest");cp.setProperty("enable.auto.commit","false");
  java.util.Set<String>topicSet=new java.util.LinkedHashSet<String>();for(String t:topics.split(","))if(t!=null&&!t.trim().isEmpty())topicSet.add(t.trim());if(topicSet.isEmpty())throw new IllegalArgumentException("KAFKA_RAW_TOPICS must contain at least one topic");FlinkKafkaConsumer<String>consumer=new FlinkKafkaConsumer<String>(new java.util.ArrayList<String>(topicSet),new SimpleStringSchema(),cp);consumer.setCommitOffsetsOnCheckpoints(true);
  SingleOutputStreamOperator<TrafficEvent>parsed=env.addSource(consumer).name("kafka-device-raw-data").process(new ProcessFunction<String,TrafficEvent>(){
   @Override public void processElement(String value,Context ctx,Collector<TrafficEvent>out){TrafficEvent e=TrafficEventParser.parse(value);if(e==null)ctx.output(PARSE_DLQ,value);else out.collect(e);}
  }).name("parse-and-normalize-traffic-event");
  Properties pp=new Properties();pp.setProperty("bootstrap.servers",brokers);pp.setProperty("acks","all");pp.setProperty("enable.idempotence","true");
  parsed.getSideOutput(PARSE_DLQ).addSink(new FlinkKafkaProducer<String>(dlq,new SimpleStringSchema(),pp)).name("parse-dlq");
  parsed.getSideOutput(PARSE_DLQ).addSink(new RawQuarantineSink(jdbc,dbUser,dbPass,dbDriver)).name("gaussdb-raw-message-quarantine");
  parsed.addSink(new RawEventSink(jdbc,dbUser,dbPass,dbDriver)).name("gaussdb-raw-event-landing").uid("gaussdb-raw-event-landing-v1");
  if(Boolean.parseBoolean(req("SIMULATOR_SOURCE_TABLE_SINK_ENABLED","false"))){
   if(!"STAGING".equalsIgnoreCase(req("SIMULATOR_SOURCE_TABLE_SINK_MODE",""))||!"I_UNDERSTAND_STAGING_ONLY".equals(req("SIMULATOR_SOURCE_TABLE_SINK_ACK","")))
    throw new IllegalArgumentException("Simulator source-table sink requires MODE=STAGING and ACK=I_UNDERSTAND_STAGING_ONLY");
   parsed.filter(new org.apache.flink.api.common.functions.FilterFunction<TrafficEvent>(){
    @Override public boolean filter(TrafficEvent e){return "IOTDA_SIMULATOR".equals(e.sourceSystem)&&"INSERT".equals(e.operationType)&&!"ServiceAreaCapture".equals(e.stateType);}
   }).addSink(new SimulatorSourceTableSink(jdbc,dbUser,dbPass,dbDriver)).name("staging-simulator-physical-source-tables").uid("staging-simulator-source-table-sink-v1");
  }
  SingleOutputStreamOperator<TrafficEvent>inserts=parsed.process(new ProcessFunction<TrafficEvent,TrafficEvent>(){
   @Override public void processElement(TrafficEvent e,Context ctx,Collector<TrafficEvent>out){if("INSERT".equals(e.operationType))out.collect(e);else if("UPDATE".equals(e.operationType)||"DELETE".equals(e.operationType))ctx.output(CORRECTION_DLQ,e.rawPayload);else ctx.output(PARSE_DLQ,e.rawPayload);}
  }).name("append-only-operation-gate");
  inserts.getSideOutput(CORRECTION_DLQ).addSink(new FlinkKafkaProducer<String>(correctionDlq,new SimpleStringSchema(),pp)).name("correction-dlq");
  inserts.getSideOutput(PARSE_DLQ).addSink(new FlinkKafkaProducer<String>(dlq,new SimpleStringSchema(),pp)).name("operation-type-dlq");
  SingleOutputStreamOperator<TrafficEvent>deduped=inserts.keyBy(EventDedupFunction::key).process(new EventDedupFunction(7)).name("global-event-id-dedup");
  deduped.getSideOutput(EventDedupFunction.CONFLICT).addSink(new FlinkKafkaProducer<String>(dlq,new SimpleStringSchema(),pp)).name("event-id-conflict-dlq");
  DataStream<TrafficEvent>timed=deduped.assignTimestampsAndWatermarks(WatermarkStrategy.<TrafficEvent>forBoundedOutOfOrderness(Duration.ofSeconds(60)).withTimestampAssigner((e,t)->e.eventTimeMillis));
  DataStream<DictionarySnapshot>dict=env.addSource(new RedisDictionarySource(redisCluster,redisHost,redisPort,redisPass,redisDb)).name("redis-location-dictionary-source").setParallelism(1);
  BroadcastStream<DictionarySnapshot>broadcast=dict.broadcast(TrailAggregateFunction.DICTIONARY_STATE);
  SingleOutputStreamOperator<TrailRecord>trails=timed.keyBy(TrafficEvent::getPlateKey).connect(broadcast).process(new TrailAggregateFunction(jobVersion)).name("vehicle-trail-aggregate").uid("vehicle-trail-aggregate-v1");
  trails.addSink(new GaussDbTrailVersionSink(jdbc,dbUser,dbPass,dbDriver)).name("gaussdb-trail-version-history").uid("gaussdb-trail-version-history-v1");
  trails.addSink(new GaussDbTrailSink(jdbc,dbUser,dbPass,dbDriver)).name("gaussdb-zdata-trail-fitting-latest").uid("gaussdb-trail-fitting-latest-v1");
  trails.getSideOutput(TrailAggregateFunction.LIVE).addSink(new RedisLiveTrailSink(redisCluster,redisHost,redisPort,redisPass,redisDb)).name("redis-live-trail").uid("redis-live-trail-sink-v1");
  trails.getSideOutput(TrailAggregateFunction.DLQ).addSink(new FlinkKafkaProducer<String>(dlq,new SimpleStringSchema(),pp)).name("aggregate-dlq");
  env.execute("car-monit-flink-vehicle-trail");
 }
 private static String req(String k,String d){String v=System.getenv(k);return v==null||v.trim().isEmpty()?d:v.trim();}
}