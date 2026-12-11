package com.ruoyi.contract.json;

/**
 * JSON 语法错误。
 *
 * <p>刻意继承 {@link IllegalArgumentException} 而不是受检异常：解析失败在校验链路里
 * 等价于"这条事件不能用"，调用方需要的是错误码与位置，而不是层层 throws。
 *
 * @author A-契约
 * @since T-01
 */
public class JsonParseException extends IllegalArgumentException {

    private static final long serialVersionUID = 1L;

    private final int position;

    public JsonParseException(String message, int position) {
        super(message + "（位置 " + position + "）");
        this.position = position;
    }

    /** @return 出错字符在输入串中的下标（从 0 开始） */
    public int position() {
        return position;
    }
}
