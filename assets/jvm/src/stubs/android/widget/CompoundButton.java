package android.widget;

import android.content.Context;

/**
 * 桌面端 CompoundButton stub（勾选 / 开关类控件的基类）。
 *
 * <p>加固壳配置中心的「网盘开关 / 线路开关」等用 {@code Switch} / {@code CompoundButton}；
 * 原 stub 完全没有这两个类（调用即 {@code NoClassDefFoundError}）。这里保存勾选状态与
 * 监听器，渲染层读 {@link #isChecked()} 显示、点击时回调宿主。
 */
public class CompoundButton extends TextView {

    public interface OnCheckedChangeListener {
        void onCheckedChanged(CompoundButton buttonView, boolean isChecked);
    }

    private boolean checked = false;
    private OnCheckedChangeListener checkedListener;

    public CompoundButton(Context context) {
        super(context);
    }

    public boolean isChecked() {
        return checked;
    }

    public void setChecked(boolean checked) {
        if (this.checked == checked) return;
        this.checked = checked;
        if (checkedListener != null) {
            checkedListener.onCheckedChanged(this, checked);
        }
    }

    public void toggle() {
        setChecked(!checked);
    }

    public void setOnCheckedChangeListener(OnCheckedChangeListener listener) {
        this.checkedListener = listener;
    }
}
