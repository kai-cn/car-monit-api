package com.ruoyi.base.portal.adapter.toll;

import java.sql.Connection;
import java.sql.SQLException;

/**
 * 连接工厂。刻意不引入连接池框架：T-16 只要求"能读 Gold"，
 * 池化参数（最大连接、空闲回收、超时）属于部署配置，交给运维在数据源层解决。
 *
 * <p>工厂而不是 {@code DataSource}：Portal 读的是 StarRocks（MySQL 协议），
 * 与业务主库不是同一个库；共用 {@code DataSource} 会让"门户查询把主库连接池打满"
 * 这种事故变成默认行为。
 */
@FunctionalInterface
public interface ConnectionFactory {

    Connection open() throws SQLException;
}
