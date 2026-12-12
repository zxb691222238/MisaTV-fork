package android.app;

import android.content.Context;
import android.content.DialogInterface;
import android.view.View;

/**
 * 桌面端 AlertDialog stub。
 *
 * <p>原 stub 的 {@code Builder} 把 title / message / view / 按钮监听器**全部丢弃**，
 * {@code show()} 只 {@code create()} 不真正 show —— 整条
 * {@code new AlertDialog.Builder(ctx).setTitle(..).setView(..).setPositiveButton(..).show()}
 * 语法合法、运行时完全静默。这里保存配置并在 show 时交给 {@link Dialog} → {@code UiBridge}。
 */
public class AlertDialog extends Dialog {

    public static final int BUTTON_POSITIVE = -1;
    public static final int BUTTON_NEGATIVE = -2;
    public static final int BUTTON_NEUTRAL = -3;

    private View view;
    private CharSequence message;
    private final CharSequence[] buttonText = new CharSequence[3];
    private final OnClickListener[] buttonListener = new OnClickListener[3];

    public AlertDialog(Context context) {
        super(context);
    }

    public void setView(View view) {
        this.view = view;
    }

    public View getView() {
        return view;
    }

    public void setMessage(CharSequence message) {
        this.message = message;
    }

    public CharSequence getMessage() {
        return message;
    }

    public void setButton(int which, CharSequence text, OnClickListener listener) {
        int slot = slotOf(which);
        if (slot < 0) return;
        buttonText[slot] = text;
        buttonListener[slot] = listener;
    }

    public CharSequence getButtonText(int which) {
        int slot = slotOf(which);
        return slot < 0 ? null : buttonText[slot];
    }

    /** 供渲染层 / 桥接层在用户点击按钮时回调蜘蛛的监听器。 */
    public void clickButton(int which) {
        int slot = slotOf(which);
        if (slot < 0) return;
        OnClickListener listener = buttonListener[slot];
        if (listener != null) listener.onClick(this, which);
    }

    private static int slotOf(int which) {
        if (which == BUTTON_POSITIVE) return 0;
        if (which == BUTTON_NEGATIVE) return 1;
        if (which == BUTTON_NEUTRAL) return 2;
        return -1;
    }

    public static class Builder {

        private final Context mContext;
        private CharSequence title;
        private CharSequence message;
        private View view;
        private boolean cancelable = true;
        private CharSequence positiveText;
        private OnClickListener positiveListener;
        private CharSequence negativeText;
        private OnClickListener negativeListener;
        private CharSequence neutralText;
        private OnClickListener neutralListener;
        private OnDismissListener dismissListener;
        private OnCancelListener cancelListener;

        public Builder(Context context) {
            mContext = context;
        }

        public Builder setTitle(CharSequence title) {
            this.title = title;
            return this;
        }

        public Builder setTitle(int resid) {
            return this;
        }

        public Builder setMessage(CharSequence message) {
            this.message = message;
            return this;
        }

        public Builder setMessage(int resid) {
            return this;
        }

        public Builder setView(View view) {
            this.view = view;
            return this;
        }

        public Builder setIcon(int iconId) {
            return this;
        }

        public Builder setCancelable(boolean cancelable) {
            this.cancelable = cancelable;
            return this;
        }

        public Builder setPositiveButton(CharSequence text, OnClickListener listener) {
            positiveText = text;
            positiveListener = listener;
            return this;
        }

        public Builder setPositiveButton(int resid, OnClickListener listener) {
            positiveListener = listener;
            return this;
        }

        public Builder setNegativeButton(CharSequence text, OnClickListener listener) {
            negativeText = text;
            negativeListener = listener;
            return this;
        }

        public Builder setNegativeButton(int resid, OnClickListener listener) {
            negativeListener = listener;
            return this;
        }

        public Builder setNeutralButton(CharSequence text, OnClickListener listener) {
            neutralText = text;
            neutralListener = listener;
            return this;
        }

        public Builder setNeutralButton(int resid, OnClickListener listener) {
            neutralListener = listener;
            return this;
        }

        public Builder setOnDismissListener(OnDismissListener listener) {
            dismissListener = listener;
            return this;
        }

        public Builder setOnCancelListener(OnCancelListener listener) {
            cancelListener = listener;
            return this;
        }

        public AlertDialog create() {
            AlertDialog dialog = new AlertDialog(mContext);
            dialog.setTitle(title);
            dialog.setMessage(message);
            if (view != null) {
                dialog.setView(view);
                dialog.setContentView(view);
            }
            dialog.setCancelable(cancelable);
            dialog.setButton(BUTTON_POSITIVE, positiveText, positiveListener);
            dialog.setButton(BUTTON_NEGATIVE, negativeText, negativeListener);
            dialog.setButton(BUTTON_NEUTRAL, neutralText, neutralListener);
            dialog.setOnDismissListener(dismissListener);
            dialog.setOnCancelListener(cancelListener);
            return dialog;
        }

        public AlertDialog show() {
            AlertDialog dialog = create();
            dialog.show();
            return dialog;
        }
    }
}
