/*
 * @description 索引前缀覆盖（新旧链路切换开关）单测：解析、校验、生效范围、复位。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.search;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SearchTablesOverrideTest {

    @AfterEach
    void tearDown() {
        SearchTables.resetIndexPrefixOverrides();
    }

    @Test
    void defaultPrefixesAreV2() {
        Map<String, String> current = SearchTables.currentIndexPrefixes();
        assertThat(current.get("snapshot")).isEqualTo("snapshot-flow-v2");
        assertThat(current.get("fee")).isEqualTo("fee-records-v2");
        assertThat(current.get("trail")).isEqualTo("trail-fitting-v2");
    }

    @Test
    void parseAcceptsCommaSeparatedPairs() {
        Map<String, String> overrides = SearchTables.parseIndexPrefixOverrides(
                "snapshot=snapshot-flow, fee=fee-records ,trail=trail-fitting");
        assertThat(overrides).hasSize(3);
        assertThat(overrides.get("snapshot")).isEqualTo("snapshot-flow");
        assertThat(overrides.get("fee")).isEqualTo("fee-records");
        assertThat(overrides.get("trail")).isEqualTo("trail-fitting");
    }

    @Test
    void parseEmptyMeansNoOverride() {
        assertThat(SearchTables.parseIndexPrefixOverrides(null)).isEmpty();
        assertThat(SearchTables.parseIndexPrefixOverrides("   ")).isEmpty();
        assertThat(SearchTables.parseIndexPrefixOverrides(",,")).isEmpty();
    }

    @Test
    void parseRejectsUnknownLogicalTable() {
        assertThatThrownBy(() -> SearchTables.parseIndexPrefixOverrides("snapshots=snapshot-flow"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("未知逻辑表");
    }

    @Test
    void parseRejectsMalformedPair() {
        for (String bad : new String[]{"snapshot", "=snapshot-flow", "snapshot="}) {
            assertThatThrownBy(() -> SearchTables.parseIndexPrefixOverrides(bad))
                    .as("格式错误必须报错: " + bad)
                    .isInstanceOf(IllegalArgumentException.class)
                    .hasMessageContaining("格式");
        }
    }

    @Test
    void parseRejectsIllegalIndexNames() {
        // 大写、前导 -/_/+、空白与 ES 保留字符：宁可启动失败，也不要把数据写进没人读的索引
        for (String bad : new String[]{"snapshot=Snapshot-Flow", "snapshot=-snapshot",
                "snapshot=_snapshot", "snapshot=snapshot flow", "snapshot=snapshot/flow",
                "snapshot=snapshot*"}) {
            assertThatThrownBy(() -> SearchTables.parseIndexPrefixOverrides(bad))
                    .as("非法前缀必须报错: " + bad)
                    .isInstanceOf(IllegalArgumentException.class)
                    .hasMessageContaining("前缀");
        }
    }

    @Test
    void parseAcceptsOldPrefixAsKey() {
        // 按前缀写一次覆盖 5 个逻辑表：snapshot 的 5 类抓拍共用一个前缀，逐个写容易漏
        Map<String, String> overrides = SearchTables.parseIndexPrefixOverrides(
                "snapshot-flow-v2=snapshot-flow,fee-records-v2=fee-records,trail-fitting-v2=trail-fitting");
        assertThat(overrides).hasSize(9);
        for (String logical : new String[]{"snapshot", "prov", "station", "service", "weight"}) {
            assertThat(overrides.get(logical)).as(logical).isEqualTo("snapshot-flow");
        }
        assertThat(overrides.get("fee")).isEqualTo("fee-records");
        assertThat(overrides.get("trail")).isEqualTo("trail-fitting");
    }

    @Test
    void parseRejectsUnknownKey() {
        assertThatThrownBy(() -> SearchTables.parseIndexPrefixOverrides("snapshot-flow-v9=snapshot-flow"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("未知逻辑表或索引前缀");
    }

    @Test
    void applyChangesOnlyTargetedTables() {
        Map<String, String> overrides = new LinkedHashMap<>();
        overrides.put("snapshot", "snapshot-flow");
        Map<String, String> effective = SearchTables.applyIndexPrefixOverrides(overrides);

        assertThat(effective.get("snapshot")).isEqualTo("snapshot-flow");
        assertThat(effective.get("fee")).isEqualTo("fee-records-v2");

        TableSpec snapshot = SearchTables.byLogical("snapshot");
        assertThat(snapshot).isNotNull();
        assertThat(snapshot.indexPrefix()).isEqualTo("snapshot-flow");
        assertThat(snapshot.indexFor("202612")).isEqualTo("snapshot-flow-202612");
        assertThat(SearchDocumentMapper.indexName(snapshot, epochOf("2026-12-07T10:00:00")))
                .isEqualTo("snapshot-flow-202612");

        // 物理表映射不受前缀影响（CDC 侧按物理表反查逻辑表）
        assertThat(SearchTables.byPhysical("ods_rt_szdn_snapshot_flow_addcode")).isSameAs(snapshot);
        // 未覆盖的表保持原样
        assertThat(SearchTables.byLogical("trail").indexPrefix()).isEqualTo("trail-fitting-v2");
        // all() 与 byLogical() 必须一致，否则 sink 预热缓存和写入会指向不同索引
        for (TableSpec spec : SearchTables.all()) {
            assertThat(SearchTables.byLogical(spec.logicalName())).isSameAs(spec);
        }
    }

    @Test
    void resetRestoresDefaults() {
        Map<String, String> overrides = new LinkedHashMap<>();
        overrides.put("trail", "trail-fitting");
        SearchTables.applyIndexPrefixOverrides(overrides);
        assertThat(SearchTables.byLogical("trail").indexPrefix()).isEqualTo("trail-fitting");

        SearchTables.resetIndexPrefixOverrides();
        assertThat(SearchTables.byLogical("trail").indexPrefix()).isEqualTo("trail-fitting-v2");
        assertThat(SearchTables.byLogical("trail").indexFor("202612"))
                .isEqualTo("trail-fitting-v2-202612");
    }

    @Test
    void withIndexPrefixKeepsProjection() {
        TableSpec base = SearchTables.byLogical("fee");
        TableSpec renamed = base.withIndexPrefix("fee-records");
        assertThat(renamed.indexPrefix()).isEqualTo("fee-records");
        assertThat(renamed.fieldMap()).isEqualTo(base.fieldMap());
        assertThat(renamed.keyColumn()).isEqualTo(base.keyColumn());
        assertThat(renamed.timeColumn()).isEqualTo(base.timeColumn());
        assertThat(renamed.physicalTable()).isEqualTo(base.physicalTable());
        // 同名前缀不新建对象
        assertThat(base.withIndexPrefix(base.indexPrefix())).isSameAs(base);
    }

    private static long epochOf(String localDateTime) {
        return java.time.LocalDateTime.parse(localDateTime)
                .atZone(java.time.ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli();
    }
}
