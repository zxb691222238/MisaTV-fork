package android.text;

/**
 * {@link Editable} 的最简实现（StringBuilder 支撑），供 {@code EditText.getText()} 返回。
 *
 * <p>原 stub 的 {@code EditText.getText()} 恒返回 {@code null}，导致
 * {@code editText.getText().toString()} 必 NPE —— 输入类配置对话框（粘贴 cookie 等）
 * 直接崩。这里给一个能读写、{@code toString()} 正常的实现。
 */
public class SimpleEditable implements Editable {

    private final StringBuilder sb;

    public SimpleEditable() {
        this("");
    }

    public SimpleEditable(CharSequence text) {
        sb = new StringBuilder(text == null ? "" : text);
    }

    @Override
    public Editable replace(int start, int end, CharSequence text) {
        int s = Math.max(0, Math.min(start, sb.length()));
        int e = Math.max(s, Math.min(end, sb.length()));
        sb.replace(s, e, text == null ? "" : text.toString());
        return this;
    }

    @Override
    public Editable clear() {
        sb.setLength(0);
        return this;
    }

    @Override
    public boolean isEmpty() {
        return sb.length() == 0;
    }

    @Override
    public int length() {
        return sb.length();
    }

    @Override
    public char charAt(int index) {
        return sb.charAt(index);
    }

    @Override
    public CharSequence subSequence(int start, int end) {
        return sb.subSequence(start, end);
    }

    @Override
    public String toString() {
        return sb.toString();
    }
}
