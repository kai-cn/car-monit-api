package com.ruoyi.base.flink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import org.apache.flink.runtime.jobgraph.JobGraph;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.junit.jupiter.api.Test;

import java.util.Collections;

import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class VehicleTrackFlinkJobGraphTest {

    @Test
    void buildsSerializableJobGraph() throws Exception {
        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        env.setParallelism(1);
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("graph-test");
        config.setParallelism(1);
        config.setRocksdbEnabled(false);
        config.setCheckpointStorage("");
        config.setKafkaBootstrapServers("127.0.0.1:9092");
        config.setKafkaInputTopics(Collections.singletonList("device-raw-data"));
        config.setKafkaGroupId("graph-test-group");
        config.setKafkaDictionaryTopic("");
        config.setDlqEnabled(false);
        config.setGaussWriteLatest(false);
        config.setGaussWriteVersion(false);
        config.setGaussWriteOutbox(false);
        config.setTrailVersionTopic("");
        config.validate();
        VehicleTrackFlinkJob.buildGraph(env, config);
        JobGraph jobGraph = env.getStreamGraph().getJobGraph();
        assertNotNull(jobGraph);
        assertTrue(jobGraph.getNumberOfVertices() >= 5);
    }
}
