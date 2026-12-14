package com.ruoyi.base.scheduler;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;

/**
 * 归属门禁：每一个 {@code @Scheduled} 都必须有 {@link LeaderOnly}。
 *
 * <p>没有归属的定时任务 = 一个没人管的重复写入点。这类缺陷不会让任何测试变红，
 * 只会在多副本上线后表现为"同一窗口两份结果"，而那时已经很难定位到是哪台机器写的。
 *
 * <p>白名单的共同点是"每个实例都必须跑"：
 * {@link LeaderHeartbeat#beat()}（选主本身）、
 * {@code UumHealthProbe#probe()}（上游探活——只有 leader 探活，follower 会一直活在自己的缓存里）、
 * {@code PlateColorDictionary#scheduledRefresh()}（本地字典缓存——T-11 后字典读的是
 * GaussDB 副本表，只有 leader 刷新会让 follower 的缓存永远为空；它不是写点，
 * 重复执行只是多读一次小表）。
 *
 * @author A-调度
 * @since T-04
 */
class ScheduledTaskOwnershipTest {

    private static final Path SOURCE_ROOT = Paths.get("src", "main", "java");

    /** 允许没有 @LeaderOnly 的定时任务：类名#方法名 -> 理由。 */
    private static final Set<String> EXEMPT = Set.of(
            "LeaderHeartbeat#beat",
            "UumHealthProbe#probe",
            "PlateColorDictionary#scheduledRefresh");

    @Test
    void everyScheduledMethodIsOwned() throws IOException {
        List<String> problems = new ArrayList<>();
        int scheduled = 0;

        try (Stream<Path> files = Files.walk(SOURCE_ROOT)) {
            for (Path file : files.filter(p -> p.toString().endsWith(".java")).toList()) {
                List<String> lines = Files.readAllLines(file, StandardCharsets.UTF_8);
                for (int i = 0; i < lines.size(); i++) {
                    if (!lines.get(i).trim().startsWith("@Scheduled")) {
                        continue;
                    }
                    scheduled++;
                    String owner = file.getFileName().toString().replace(".java", "")
                            + "#" + simpleName(methodName(lines, i));
                    if (!hasLeaderOnly(lines, i) && !EXEMPT.contains(owner)) {
                        problems.add(relativize(file) + ":" + (i + 1) + " " + methodName(lines, i));
                    }
                }
            }
        }

        assertThat(problems).as("@Scheduled 缺少 @LeaderOnly（多实例会重复执行）").isEmpty();
        assertThat(scheduled).as("定时任务数量（口径：源码里 @Scheduled 注解数）")
                .isGreaterThanOrEqualTo(20);
    }

    @Test
    void exemptListIsStillNeeded() throws IOException {
        // 白名单不能变成"永久豁免"：条目对应的类里如果已经没有 @Scheduled，
        // 说明结构变了，白名单该删掉，否则它会掩盖以后新增的无归属任务。
        List<String> stale = new ArrayList<>();
        try (Stream<Path> files = Files.walk(SOURCE_ROOT)) {
            List<Path> javaFiles = files.filter(p -> p.toString().endsWith(".java")).toList();
            for (String entry : EXEMPT) {
                String simpleName = entry.substring(0, entry.indexOf('#'));
                Path owner = javaFiles.stream()
                        .filter(p -> p.getFileName().toString().equals(simpleName + ".java"))
                        .findFirst().orElse(null);
                if (owner == null || !Files.readString(owner, StandardCharsets.UTF_8).contains("@Scheduled")) {
                    stale.add(entry);
                }
            }
        }
        assertThat(stale).as("白名单里已经没有 @Scheduled 的条目（应删除，否则会掩盖新增任务）").isEmpty();
    }

    @Test
    void unitsAreDeclaredConstants() throws IOException {
        // @LeaderOnly 的值必须是 SchedulerUnit 的常量，不能是随手写的字符串
        List<String> bad = new ArrayList<>();
        try (Stream<Path> files = Files.walk(SOURCE_ROOT)) {
            for (Path file : files.filter(p -> p.toString().endsWith(".java")).toList()) {
                List<String> lines = Files.readAllLines(file, StandardCharsets.UTF_8);
                for (String line : lines) {
                    String trimmed = line.trim();
                    if (trimmed.startsWith("@LeaderOnly(") && !trimmed.contains("SchedulerUnit.")) {
                        bad.add(relativize(file) + ": " + trimmed);
                    }
                }
            }
        }
        assertThat(bad).as("单元名请用 SchedulerUnit 常量").isEmpty();
    }

    /** 从 @Scheduled 往上找（中间允许有其它注解），遇到方法签名即停。 */
    private static boolean hasLeaderOnly(List<String> lines, int scheduledIndex) {
        for (int i = scheduledIndex - 1; i >= 0 && i >= scheduledIndex - 8; i--) {
            String trimmed = lines.get(i).trim();
            if (trimmed.startsWith("@LeaderOnly")) {
                return true;
            }
            boolean annotation = trimmed.startsWith("@");
            boolean blank = trimmed.isEmpty();
            if (!annotation && !blank) {
                return false;
            }
        }
        return false;
    }

    private static String methodName(List<String> lines, int scheduledIndex) {
        for (int i = scheduledIndex + 1; i < Math.min(lines.size(), scheduledIndex + 6); i++) {
            String trimmed = lines.get(i).trim();
            if (trimmed.contains("(") && !trimmed.startsWith("@") && !trimmed.startsWith("//")) {
                return trimmed;
            }
        }
        return "?";
    }

    /** {@code public void beat() {} -> beat} */
    private static String simpleName(String signature) {
        int paren = signature.indexOf('(');
        if (paren < 0) {
            return signature;
        }
        String head = signature.substring(0, paren).trim();
        int space = head.lastIndexOf(' ');
        return space < 0 ? head : head.substring(space + 1);
    }

    private static String relativize(Path file) {
        return SOURCE_ROOT.relativize(file).toString();
    }
}
