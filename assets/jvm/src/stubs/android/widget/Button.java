package android.widget;

import android.content.Context;
import android.util.AttributeSet;

/**
 * 桌面端 Button stub。
 *
 * <p>原 stub 用 no-op / 硬编码覆盖了 {@code View} 里本可工作的
 * {@code setOnClickListener} / {@code setOnLongClickListener} / {@code setEnabled} /
 * {@code isEnabled}，导致 Button 永远拿不到监听器、永久不可点击。这里不再覆盖，
 * 全部继承 {@code View} / {@code TextView} 的真实实现。
 */
public class Button extends TextView {

    public Button(Context context) {
        super(context);
    }

    public Button(Context context, AttributeSet attrs) {
        super(context);
    }

    public Button(Context context, AttributeSet attrs, int defStyleAttr) {
        super(context);
    }
}
