/*
 * @description MyBatis-Plus IdentifierGenerator 适配：把统一雪花生成器与 worker_id 租约接入
 *              IdType.ASSIGN_ID 主键生成；租约失效时拒绝发号（fail-closed）。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage 由 SnowflakeIdConfig 创建并注册为 IdentifierGenerator Bean；应用关闭时自动 close() 释放租约。
 * @dependencies com.ruoyi.common.id.SnowflakeIdGenerator / WorkerIdLease、mybatis-plus-core。
 */
package com.ruoyi.base.config;

import com.baomidou.mybatisplus.core.incrementer.IdentifierGenerator;
import com.ruoyi.common.id.SnowflakeIdGenerator;
import com.ruoyi.common.id.WorkerIdLease;

/**
 * MyBatis-Plus 全局主键生成器（ASSIGN_ID 走统一 64 位雪花；ASSIGN_UUID 沿用 MP 默认 32 位 UUID）。
 */
public final class LeafIdentifierGenerator implements IdentifierGenerator, AutoCloseable {

    private final SnowflakeIdGenerator generator;
    private final WorkerIdLease lease;

    public LeafIdentifierGenerator(SnowflakeIdGenerator generator, WorkerIdLease lease) {
        this.generator = generator;
        this.lease = lease;
    }

    @Override
    public Number nextId(Object entity) {
        if (!lease.alive()) {
            throw new IllegalStateException(
                    "worker_id=" + lease.workerId() + " 的雪花租约已失效（backend=" + lease.backend()
                            + "）；拒绝继续发号以避免与其他进程碰撞");
        }
        return generator.nextId();
    }

    public SnowflakeIdGenerator generator() {
        return generator;
    }

    public WorkerIdLease lease() {
        return lease;
    }

    @Override
    public void close() {
        lease.close();
    }
}
