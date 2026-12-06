package com.ruoyi.base.service.optimization;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.InjectMocks;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.when;

/**
 * 锁定对账索引口径：轨迹必须查 v2 读别名。
 *
 * 背景（06 文档 §14.4）：Flink v2 把轨迹写到 trail-fitting-v2-*，老逻辑索引 trail_fitting
 * 上没有这些文档（实测 404）。若对账退回 getTrailIndex()，trail 对账会恒报「ES 全缺」，
 * 进而触发 repair 全量重灌——既慢又会掩盖真实漂移。
 */
@ExtendWith(MockitoExtension.class)
class GaussEsConsistencyServiceIndexTest {

    @Mock
    private EsIndexManageService indexManageService;

    @InjectMocks
    private GaussEsConsistencyService service;

    @Test
    void trailReconciliationUsesV2ReadAlias() {
        when(indexManageService.getTrailQueryIndex()).thenReturn("trail-fitting-v2-read");

        assertEquals("trail-fitting-v2-read",
                service.resolveIndexName(UnifiedQueryService.DataSource.TRAIL));
    }

    @Test
    void snapshotAndFeeKeepPhysicalIndexNames() {
        when(indexManageService.getSnapshotIndex()).thenReturn("snapshot_flow");
        when(indexManageService.getFeeIndex()).thenReturn("fee_records");

        assertEquals("snapshot_flow",
                service.resolveIndexName(UnifiedQueryService.DataSource.SNAPSHOT));
        assertEquals("fee_records",
                service.resolveIndexName(UnifiedQueryService.DataSource.FEE));
    }
}
