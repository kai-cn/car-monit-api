/**
 * Portal 对外能力：18 个指标端点、响应元数据、降级阶梯。
 *
 * <p><b>归属</b>：A-API / T-07、T-16。详见 {@code docs/unified-platform/write-domains.md}。
 *
 * <p><b>契约</b>：{@code docs/unified-platform/appendix/F-portal-metrics-openapi.yaml}
 * 与 {@code appendix/C-指标注册表.csv}。新增端点先改 OpenAPI，再写实现。
 *
 * <p><b>冻结边界</b>：旧 {@code /api/v1/bigscreen/stats/*} 的 <b>body 一个字节都不能变</b>
 * （Backend 直接反序列化裸 {@code List}/{@code VO}）。元数据只走 Header：
 * {@code X-Data-Source / X-As-Of / X-Age-Ms / X-Degrade / X-Cache / X-Metric-Version}。
 *
 * <p><b>降级</b>：L0–L5 阶梯。<b>任何降级不得返回无 {@code asOf} 的数字，
 * 不得把失败伪装成空结果</b>——前端必须能区分"无数据"和"数据不可用"。
 *
 * <p><b>权限</b>：本包<b>不做</b>权限过滤。org scope 由 {@code auth} 包在入口求交后注入，
 * 在这里再做一次等于把数据权限留在消费端，违反 ADR-009。
 *
 * @author A-API
 * @since T-00（骨架）；T-07 实现
 */
package com.ruoyi.base.portal;
