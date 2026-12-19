package android.widget;

import android.content.Context;
import android.graphics.Typeface;
import android.text.Editable;
import android.view.View;
import com.kniephos.uibridge.UiBridge;

/**
 * 桌面端 TextView stub。
 *
 * <p>相对原 stub 的改动：
 * <ul>
 *   <li>补 {@code setTextSize(int, float)} —— aowu {@code AiBot} 用的就是这个重载，原 stub 缺失；</li>
 *   <li>保存 hint / 文字颜色 / 字号，供 Flutter 渲染层读取；</li>
 *   <li>不再覆盖 {@code setPadding} / {@code setLayoutParams} —— 原 stub 用 no-op 覆盖了
 *       {@code View} 里本可工作的实现，导致内边距 / 布局参数静默失效。</li>
 * </ul>
 */
public class TextView extends View {

    private CharSequence mText = "";
    private CharSequence mHint;
    private int mTextColor = 0xFF000000;
    private float mTextSize = 14f;
    private int mGravity = 0;
    private int mMaxLines = Integer.MAX_VALUE;
    private boolean mSingleLine = false;

    public TextView(Context context) {
        super(context);
    }

    public void setText(CharSequence text) {
        mText = text == null ? "" : text;
        UiBridge.textChanged(this);
    }

    public void setText(int resid) {}

    public CharSequence getText() {
        return mText;
    }

    public Editable getEditableText() {
        return null;
    }

    public void setHint(CharSequence hint) {
        mHint = hint;
    }

    public void setHint(int resid) {}

    public CharSequence getHint() {
        return mHint;
    }

    public void setSingleLine(boolean singleLine) {
        mSingleLine = singleLine;
    }

    public boolean isSingleLine() {
        return mSingleLine;
    }

    public void setMaxLines(int maxLines) {
        mMaxLines = maxLines;
    }

    public int getMaxLines() {
        return mMaxLines;
    }

    public void setTextSize(float size) {
        mTextSize = size;
    }

    public void setTextSize(int unit, float size) {
        mTextSize = size;
    }

    public float getTextSize() {
        return mTextSize;
    }

    public void setTextColor(int color) {
        mTextColor = color;
    }

    public int getTextColor() {
        return mTextColor;
    }

    public void setTypeface(Typeface tf) {}

    public void setTypeface(Typeface tf, int style) {}

    public void setGravity(int gravity) {
        mGravity = gravity;
    }

    public int getGravity() {
        return mGravity;
    }

    // —— 加固壳配置中心搭建对话框时用到、原 stub 缺失的方法 ——

    public void setMinHeight(int minHeight) {}

    public void setMinWidth(int minWidth) {}

    public void setMinLines(int minLines) {}

    public void setInputType(int type) {}

    public void setImeOptions(int imeOptions) {}

    public void setHorizontallyScrolling(boolean whether) {}

    public void setMarqueeRepeatLimit(int marqueeRepeatLimit) {}

    public void setHintTextColor(int color) {}

    public int getCurrentTextColor() {
        return mTextColor;
    }

    public int getSelectionStart() {
        return mText.length();
    }

    public Typeface getTypeface() {
        return null;
    }

    public int length() {
        return mText.length();
    }
}
