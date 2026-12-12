/**
 * Portal 指标取数适配层（T-16）。
 *
 * <p>本包只做一件事：把 {@code lh_gold.dws_*} 的表结构翻译成 {@code MetricsSource}，
 * 并提供一个"Gold 为主、旧链路为影"的双读装饰器。它不校验请求（那是
 * {@code PortalQueryValidator}）、不做鉴权（那是 {@code OrgScopeGuard}）、
 * 不拼响应（那是 {@code PortalMetricsService}）。
 *
 * <p>分层理由：取数是唯一会随数据平台演进而重写的部分。把它关在一个包里，
 * 将来接 StarRocks/Trino/湖仓直查时，改动不会外溢到鉴权与契约层。
 */
package com.ruoyi.base.portal.adapter.toll;
