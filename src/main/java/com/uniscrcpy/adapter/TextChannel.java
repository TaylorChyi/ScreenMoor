package com.uniscrcpy.adapter;

/**
 * 文本通道 SPI：整段文本注入（含中文，走设备 IME 通道）与输入锚点管理。
 *
 * @Author: taxiao
 * Github: https://github.com/taxiao213
 */
public interface TextChannel extends AutoCloseable {

    /** 记录输入焦点锚点（最后触摸点）；注入目标是该位置的输入框。 */
    void setAnchor(int x, int y);

    /** 追加文本到攒批队列（键盘打字路径，攒批间隔由实现决定）。 */
    void append(String text);

    /** Reports completion of buffered typing calls. The callback may run off the UI thread. */
    default void setTypingResultListener(java.util.function.Consumer<Boolean> listener) { }

    /** 立即整段注入（⌘I 对话框 / ⌘V 粘贴路径）。 */
    void injectNow(String text);

    /** Completion means the device injection call returned, with true only when it reported success. */
    default java.util.concurrent.CompletionStage<Boolean> injectNowResult(String text) {
        injectNow(text);
        return java.util.concurrent.CompletableFuture.completedFuture(false);
    }

    /** 同步冲刷攒批队列（阻塞至注入完成）。 */
    void flushSync();

    /** 异步冲刷攒批队列。 */
    void flush();

    @Override
    void close();
}
