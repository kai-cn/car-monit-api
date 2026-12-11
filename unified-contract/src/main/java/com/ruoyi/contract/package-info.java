/**
 * 统一契约运行时。
 *
 * <p>本包承载跨实现一致的规范化与校验逻辑，供两个构建体系共用：
 *
 * <ul>
 *   <li>{@code pro-business-api}（Spring Boot 2.7 / Java 8）——入参校验、导出字段哈希</li>
 *   <li>{@code car-monit-flink}（Flink 2.2.1 / Java 17）——归档前校验、{@code payloadHash} 计算</li>
 * </ul>
 *
 * <p><b>为什么必须共用一份</b>：{@code payloadHash} 用于 Kafka↔Bronze 对账与 ES {@code REBUILD}
 * 抽样。Java 与 Flink 各写一份实现，即使只在数字格式（ECMAScript {@code Number::toString}）
 * 或键排序（UTF-16 code unit）上差一点，对账也会永远失败，且失败原因极难定位。
 *
 * <p><b>权威实现</b>是 Python 侧 {@code tools/unified-platform/jcs.py}；本包是它的移植，
 * 由 {@code tests/test_jcs_parity.py} 与 {@code T-12 三方对拍门禁}保证逐例一致。
 *
 * <p><b>依赖纪律</b>：本包不得引入 Spring、Jackson、Flink 或任何三方库。
 * 需要 JSON 解析时由调用方传入已解析的结构或字符串，不在本包内选型。
 *
 * @author A-契约
 * @since T-00（骨架）；T-01 实现
 */
package com.ruoyi.contract;
