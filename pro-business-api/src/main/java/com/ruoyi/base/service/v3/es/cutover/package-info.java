/**
 * ES 别名切换门禁：bootstrap → backfill → readiness+reconcile → activate → rollback。
 *
 * <p><b>归属</b>：A-API / T-08。详见 {@code docs/unified-platform/write-domains.md}。
 *
 * <p><b>先读这段，否则会做错</b>：本工程<b>已有</b>
 * {@code POST /api/v3/es/activate?engine=legacy|es}，但它做的是
 * <b>查询引擎切换</b>（读哪条链路），<b>不是</b>设计里的<b>索引别名切换</b>。
 * 两者语义不同，不要复用同一个端点，也不要改写
 * {@code TrafficQueryEngineService}——它是现网降级开关，改坏了大屏会直接黑。
 *
 * <p><b>门禁实现</b>在 {@code tools/unified-platform/es_cutover.py}。本包只做接入，
 * <b>不要复制或改写它的判定逻辑</b>——那是标准，改了等于自己给自己发通行证。
 *
 * <p><b>三条硬约束</b>：
 * <ol>
 *   <li>别名切换必须是<b>单次</b> {@code POST /_aliases}（remove+add 同时生效）。
 *       分两次请求会出现检索真空窗口</li>
 *   <li>{@code activate} 必须带 readiness 报告，且 {@code ok=true}、{@code attested_by} 非空、
 *       {@code mapping_version} 非空；报告不合格<b>拒绝执行且不得改动别名</b></li>
 *   <li>{@code REBUILD} 域 {@code stale_docs} 必须为 0，{@code payloadHash} 抽样必须全中</li>
 * </ol>
 *
 * <p>所有操作写 append-only 状态文件 {@code .es-cutover/<alias>.json}，可审计、可续跑。
 *
 * @author A-API
 * @since T-00（骨架）；T-08 实现
 */
package com.ruoyi.base.service.v3.es.cutover;
