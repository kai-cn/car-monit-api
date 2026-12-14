package com.ruoyi.base.service.v3.bigscreen;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;

import com.ruoyi.base.scheduler.InMemoryLeaderStore;
import com.ruoyi.base.scheduler.LeaderElection;
import com.ruoyi.base.scheduler.NotLeaderException;
import com.ruoyi.base.scheduler.SchedulerUnit;
import com.ruoyi.base.service.v3.config.TrafficV3Properties;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import javax.sql.DataSource;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.ObjectProvider;

/**
 * DWS 写域必须只有 leader 能进。
 *
 * <p>为什么这条要单独测：{@code @LeaderOnly} 只挂在 {@code scheduled()} 上，
 * 而管理端点 {@code POST /v3/admin/sync/dws/backfill} 走的是 {@code backfill()}，
 * <b>不经过切面</b>。多副本部署时任何一台机器收到这个请求都会去写 {@code jl_data01.dws_*}
 * ——同一个 stat_date 被两个进程 delete+insert，正是 M5-B 要消灭的多写入者。
 *
 * <p>所以守卫下沉到 {@code backfillMillis()}（唯一写入口），两条路径都覆盖。
 *
 * @author A-调度
 * @since T-11
 */
class DwsEtlServiceLeaderTest {

    private TrafficV3Properties properties;

    private DataSource dataSource;

    @BeforeEach
    void setUp() {
        properties = new TrafficV3Properties();
        properties.getBigscreen().setStatsEnabled(true);
        properties.getBigscreen().getEtl().setEnabled(true);
        dataSource = mock(DataSource.class);
    }

    private static ObjectProvider<LeaderElection> provider(LeaderElection election) {
        return new ObjectProvider<>() {
            @Override
            public LeaderElection getObject() {
                return election;
            }
        };
    }

    private static LeaderElection electionFor(String owner, boolean acquire) {
        LeaderElection election = new LeaderElection(
                new InMemoryLeaderStore(Clock.systemUTC()), owner,
                Duration.ofSeconds(30), Clock.systemUTC(), List.of(SchedulerUnit.DWS_WORKER));
        if (acquire) {
            election.tick(); // 抢锁：抢到之后 isLeader(DWS_WORKER) 才为 true
        }
        return election;
    }

    @Test
    void 非leader写回填必须被拒且不碰数据库() throws Exception {
        DwsEtlService service = new DwsEtlService(dataSource, properties,
                provider(electionFor("pod-b", false)));

        assertThatThrownBy(() -> service.backfill("2026-11-01 00:00:00", "2026-11-02 00:00:00"))
                .isInstanceOf(NotLeaderException.class)
                .hasMessageContaining("leader")
                .hasMessageContaining(SchedulerUnit.DWS_WORKER);

        // 关键：拒绝发生在取连接之前，不能"先连上再报错"
        verify(dataSource, never()).getConnection();
    }

    @Test
    void leader可以进入写入流程() {
        DwsEtlService service = new DwsEtlService(dataSource, properties,
                provider(electionFor("pod-a", true)));

        // 越过守卫后才会去连 MySQL；本机没有 3307，必然在取连接/查询处失败。
        // 断言"失败原因不是 NotLeaderException"就够了——本用例只验证守卫不误伤 leader。
        assertThatThrownBy(() -> service.backfill("2026-11-01 00:00:00", "2026-11-02 00:00:00"))
                .isNotInstanceOf(NotLeaderException.class);
    }

    @Test
    void 关闭选主时视为单实例放行() {
        // scheduler.leader.enabled=false 的语义是"本进程唯一"，此时没有 LeaderElection Bean。
        // 若直接注入 LeaderElection，单机开发会因缺 Bean 起不来——这条钉住"允许为 null"。
        DwsEtlService service = new DwsEtlService(dataSource, properties, provider(null));

        assertThatThrownBy(() -> service.backfill("2026-11-01 00:00:00", "2026-11-02 00:00:00"))
                .isNotInstanceOf(NotLeaderException.class);
    }

    @Test
    void 定时任务仍由注解守门() throws NoSuchMethodException {
        // 两道防线都要在：注解管定时路径（静默跳过），守卫管端点路径（明确 409）。
        var method = DwsEtlService.class.getMethod("scheduled");
        assertThat(method.getAnnotation(com.ruoyi.base.scheduler.LeaderOnly.class))
                .as("scheduled() 必须带 @LeaderOnly，否则多副本会重复物化")
                .isNotNull();
    }
}
