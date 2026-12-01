package com.ruoyi.base.flink.config;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class TrailJobConfigTest {

    @Test
    void maskRedisUri() {
        assertEquals("redis://:***@127.0.0.1:6379/0",
                TrailJobConfig.maskRedisUri("redis://:secret@127.0.0.1:6379/0"));
        assertEquals("redis://127.0.0.1:6379/0",
                TrailJobConfig.maskRedisUri("redis://127.0.0.1:6379/0"));
    }

    @Test
    void validateRequiresKafkaAndGauss() {
        TrailJobConfig config = new TrailJobConfig();
        assertThrows(IllegalArgumentException.class, config::validate);
        config.setGaussUrl("jdbc:postgresql://127.0.0.1:5432/test");
        config.setGaussUsername("u");
        config.setGaussPassword("p");
        config.validate();
    }

    @Test
    void rocksdbRequiresCheckpointStorage() {
        TrailJobConfig config = new TrailJobConfig();
        config.setGaussUrl("jdbc:postgresql://127.0.0.1:5432/test");
        config.setGaussUsername("u");
        config.setGaussPassword("p");
        config.setRocksdbEnabled(true);
        assertThrows(IllegalArgumentException.class, config::validate);
        config.setCheckpointStorage("file:///tmp/flink-checkpoints");
        config.validate();
    }

    @Test
    void tableNamesAreQualified() {
        TrailJobConfig config = new TrailJobConfig();
        config.setGaussSchema("jl_data01");
        assertEquals("jl_data01.zdata_trail_fitting", config.latestTable());
        assertEquals("jl_data01.zdata_trail_fitting_version", config.versionTable());
    }
}
