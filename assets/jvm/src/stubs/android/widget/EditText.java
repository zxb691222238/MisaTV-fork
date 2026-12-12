package android.widget;

import android.content.Context;
import android.text.Editable;
import android.text.SimpleEditable;

/**
 * 桌面端 EditText stub。
 *
 * <p>原 stub 的 {@code getText()} / {@code getEditableTextNonNull()} 恒返回 {@code null}，
 * {@code editText.getText().toString()} 必 NPE —— 输入类配置对话框（粘贴网盘 cookie）
 * 直接崩。这里保存真实文本并返回可读写的 {@link Editable}。
 */
public class EditText extends TextView {

    private final SimpleEditable editable = new SimpleEditable();

    public EditText(Context context) {
        super(context);
    }

    @Override
    public void setText(CharSequence text) {
        editable.clear();
        if (text != null) editable.replace(0, 0, text);
        super.setText(text);
    }

    @Override
    public Editable getText() {
        return editable;
    }

    public Editable getEditableTextNonNull() {
        return editable;
    }

    @Override
    public Editable getEditableText() {
        return editable;
    }

    @Override
    public void setHint(CharSequence hint) {
        super.setHint(hint);
    }

    public void setInputType(int type) {}

    public void setSelection(int index) {}

    public int getSelectionStart() {
        return editable.length();
    }

    public int getSelectionEnd() {
        return editable.length();
    }
}
