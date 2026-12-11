/**
 * ES 读写服务（既有实现，<b>不属于任何并行任务</b>）。
 *
 * <p>本包已有生产代码：{@code TrafficEsIndexService}、{@code CarWarningSearchService}、
 * {@code TrafficDocumentBuilder}、{@code CarWarningDocumentBuilder}、
 * {@code CarWarningBackfillService}。它们是 v3 架构的现存资产，<b>默认不动</b>。
 *
 * <p>并行任务想改这里的任何一行，必须先在该任务的 PR 里说明理由，并跑通
 * {@code api-e2e} 与 ES 查询回归。把这里当"顺手重构"的试验田是最容易引发
 * 线上检索故障的做法。
 *
 * <p>ES 五步门禁（别名切换）的独占写域是子包 {@link com.ruoyi.base.service.v3.es.cutover}，
 * 由 T-08 负责；<b>不要把它塞回本包</b>。
 *
 * @author 既有 v3 实现（无并行任务归属）
 * @since v3
 */
package com.ruoyi.base.service.v3.es;
