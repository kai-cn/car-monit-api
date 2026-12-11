package com.ruoyi.contract.jcs;

/**
 * JCS 规范化失败。
 *
 * <p>与 Python 侧 {@code jcs.JcsError} 一一对应：两侧遇到同一份非法输入必须都失败，
 * 且都要映射到事件校验的 {@code H001}（payloadHash 无法计算），否则"Java 放行、
 * Python 拒收"这类分叉只会在生产对账时才暴露。
 *
 * @author A-契约
 * @since T-01
 */
public class JcsException extends IllegalArgumentException {

    private static final long serialVersionUID = 1L;

    public JcsException(String message) {
        super(message);
    }

    public JcsException(String message, Throwable cause) {
        super(message, cause);
    }
}
