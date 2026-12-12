package com.ruoyi.base.service.v3.es.cutover;

import java.util.List;

/**
 * 别名现状探测（只读）。
 *
 * <p>回滚必须<b>先看现状再动手</b>：别名可能已经被别人切过、可能挂着两个索引、
 * 目标索引可能已经过了 7 天保留被删。这三件事任何一件成立，盲目发 {@code _aliases}
 * 都会把"回滚"变成"第二次事故"。
 */
public interface AliasInspector {

    /** 别名当前指向的索引列表；别名不存在返回空列表。 */
    List<String> indicesOf(String alias);

    /** 索引是否存在（用于判断旧索引是否还在保留期内）。 */
    boolean exists(String index);
}
