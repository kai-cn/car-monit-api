/**
 * 统一契约运行时。
 *
 * <p>本包承载跨实现一致的规范化与校验逻辑，供两个构建体系共用：
 *
 * <ul>
 *   <li>{@code pro-business-api}（Spring Boot 4.1.2 / Java 21）——入参校验、导出字段哈希</li>
 *   <li>{@code car-monit-flink}（Flink 2.2.1 / Java 17）——归档前校验、{@code payloadHash} 计算</li>
 * </ul>
 *
 * <p><b>为什么必须共用一份</b>：{@code payloadHash} 用于 Kafka↔Bronze 对账与 ES {@code REBUILD}
 * 抽样。Java 与 Flink 各写一份实现，即使只在数字格式（ECMAScript {@code Number::toString}）
 * 或键排序（UTF-16 code unit）上差一点，对账也会永远失败，且失败原因极难定位。
 *
 * <p><b>权威实现</b>是 Python 侧 {@code tools/unified-platform/jcs.py}；本包是它的移植，
 * 由 {@code tools/unified-platform/tests/test_contract_parity.py}（T-12）保证逐例一致：
 * 20 个 RFC 向量 + 1 万组随机双精度 + 3 千组嵌套结构零差异。
 *
 * <p><b>依赖纪律</b>：本包不得引入 Spring、Jackson、Flink 或任何三方库。
 * 自带一个严格 RFC 8259 解析器（{@code json} 子包），消费方若已有解析好的结构，
 * 也可以直接构造 {@link com.ruoyi.contract.json.JsonValue} 跳过解析。
 *
 * @author A-契约
 * @since T-00（骨架）；T-01 实现
 */
package com.ruoyi.contract;
