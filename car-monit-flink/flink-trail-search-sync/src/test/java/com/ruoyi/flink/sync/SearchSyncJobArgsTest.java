package com.ruoyi.flink.sync;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;

/** 锁定 CLI 参数归一化：`--k=v` 与 `--k v` 必须等价。 */
class SearchSyncJobArgsTest {

    @Test
    void splitsEqualsForm() {
        String[] in = {"--bootstrap-servers=kafka:29092", "--es=http://es:9200", "--group=a8"};
        assertArrayEquals(new String[]{
                "--bootstrap-servers", "kafka:29092",
                "--es", "http://es:9200",
                "--group", "a8"}, SearchSyncJob.normalizeArgs(in));
    }

    @Test
    void keepsSpaceFormAndFlags() {
        String[] in = {"--bootstrap-servers", "kafka:29092", "--verbose"};
        assertArrayEquals(in, SearchSyncJob.normalizeArgs(in));
    }

    @Test
    void doesNotSplitValuesContainingEquals() {
        String[] in = {"--jdbc-url", "jdbc:postgresql://h/db?a=b", "--x=1=2"};
        assertArrayEquals(new String[]{"--jdbc-url", "jdbc:postgresql://h/db?a=b", "--x", "1=2"},
                SearchSyncJob.normalizeArgs(in));
    }
}
