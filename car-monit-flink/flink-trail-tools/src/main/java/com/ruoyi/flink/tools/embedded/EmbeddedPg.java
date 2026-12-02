/*
 * @description 内嵌 PostgreSQL 封装。GaussDB 与 openGauss 均兼容 PostgreSQL 协议与 DDL 方言，
 *              本机无 GaussDB 实例时用真实 PG 15 验证建表、text[] 数组写入、分区与 upsert 语义，
 *              比 H2 兼容模式更接近生产行为（H2 不支持 text[] 与 PL/pgSQL）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools.embedded;

import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.Comparator;
import java.util.stream.Stream;

/**
 * 内嵌 PostgreSQL 实例。
 *
 * <p>数据目录固定放在工程 {@code target/embedded-pg/} 下，而不是系统临时目录：
 * zonky 默认写 {@code java.io.tmpdir}，在 Windows 上即 C 盘用户临时目录。
 * 一次 e2e 的 PG 数据目录可达数 GB，若进程被强杀（超时、Ctrl+C、磁盘满），
 * 目录不会被清理，反复运行会把系统盘写满——本项目已实际发生过一次
 * （累计 8.7 GB，导致 Flink 无法启动）。放到工程内既避免污染系统盘，
 * 也便于随 {@code mvn clean} 一并清理。</p>
 */
public class EmbeddedPg implements AutoCloseable {

    /** 工程内数据目录根，相对当前工作目录（模块根）。 */
    private static final String DATA_ROOT = "target/embedded-pg";

    /** 遗留目录保留时长：超过该时长且未被当前进程使用的目录视为上次运行的残留。 */
    private static final long STALE_MILLIS = 6L * 3600 * 1000;

    private final EmbeddedPostgres postgres;
    private final File dataDirectory;

    private EmbeddedPg(EmbeddedPostgres postgres, File dataDirectory) {
        this.postgres = postgres;
        this.dataDirectory = dataDirectory;
    }

    public static EmbeddedPg start() throws IOException {
        return start(false);
    }

    /**
     * 关闭 fsync 的实例，仅用于批量造数/压测数据准备。
     * 数据可丢弃、可重造时用持久性换吞吐是标准做法；端到端校验必须使用 {@link #start()}。
     */
    public static EmbeddedPg startForBulkLoad() throws IOException {
        return start(true);
    }

    private static EmbeddedPg start(boolean bulkLoad) throws IOException {
        cleanStaleDirectories();
        File dataDir = new File(DATA_ROOT, "run-" + System.currentTimeMillis()).getAbsoluteFile();
        Files.createDirectories(dataDir.toPath());

        EmbeddedPostgres.Builder builder = EmbeddedPostgres.builder()
                .setPort(0)
                .setDataDirectory(dataDir)
                .setCleanDataDirectory(true);
        if (bulkLoad) {
            builder.setServerConfig("fsync", "off")
                    .setServerConfig("synchronous_commit", "off")
                    .setServerConfig("full_page_writes", "off");
        }
        return new EmbeddedPg(builder.start(), dataDir);
    }

    /**
     * 清理上次运行残留的数据目录。
     *
     * <p>只删除超过 {@link #STALE_MILLIS} 且不含活动 {@code postmaster.pid} 的目录，
     * 避免误删并行运行的另一个实例。</p>
     */
    private static void cleanStaleDirectories() {
        Path root = Paths.get(DATA_ROOT);
        if (!Files.isDirectory(root)) {
            return;
        }
        long threshold = System.currentTimeMillis() - STALE_MILLIS;
        try (Stream<Path> children = Files.list(root)) {
            children.filter(Files::isDirectory).forEach(dir -> {
                try {
                    if (Files.getLastModifiedTime(dir).toMillis() > threshold) {
                        return;
                    }
                    Path pidFile = dir.resolve("postmaster.pid");
                    if (Files.exists(pidFile)) {
                        return;
                    }
                    deleteRecursively(dir);
                } catch (IOException ignored) {
                    // 清理失败不影响本次运行，留给下次或 mvn clean
                }
            });
        } catch (IOException ignored) {
            // 目录不可读时直接跳过
        }
    }

    private static void deleteRecursively(Path dir) throws IOException {
        // zonky 的 close() 已删除目录时这里会不存在；Files.walk 对不存在的路径会抛
        // NoSuchFileException，必须显式短路，否则关闭阶段会覆盖正常退出码
        if (!Files.exists(dir)) {
            return;
        }
        try (Stream<Path> walk = Files.walk(dir)) {
            walk.sorted(Comparator.reverseOrder()).forEach(path -> {
                try {
                    Files.deleteIfExists(path);
                } catch (IOException ignored) {
                    // 单个文件被占用时忽略，避免影响整体流程
                }
            });
        }
    }

    public String jdbcUrl() {
        return postgres.getJdbcUrl("postgres", "postgres");
    }

    public Connection connection() throws SQLException {
        return DriverManager.getConnection(jdbcUrl(), "postgres", "");
    }

    @Override
    public void close() throws IOException {
        try {
            postgres.close();
        } finally {
            // close() 正常会清理，但 Windows 上文件句柄释放有延迟，这里兜底再删一次
            deleteRecursively(dataDirectory.toPath());
        }
    }
}
