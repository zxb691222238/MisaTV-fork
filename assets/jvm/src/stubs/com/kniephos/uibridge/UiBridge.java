package com.kniephos.uibridge;

import android.app.Dialog;

/**
 * 桌面端「原生对话框 → Flutter」桥接的入口。
 *
 * <p>阶段 1 只提供事件钩子：{@code Dialog.show()} / {@code dismiss()} 时回调监听器。
 * 阶段 2 由宿主（SpiderHost）注册监听器，把对话框的视图树序列化后经 stdout 推给 Dart，
 * 并从 stdin 收回 click / input / dismiss 命令。
 */
public final class UiBridge {

    private UiBridge() {}

    public interface Listener {
        void onDialogShown(Dialog dialog);

        void onDialogDismissed(Dialog dialog);
    }

    private static volatile Listener listener;

    public static void setListener(Listener l) {
        listener = l;
    }

    public static void dialogShown(Dialog dialog) {
        Listener l = listener;
        if (l != null) {
            try {
                l.onDialogShown(dialog);
            } catch (Throwable t) {
                System.err.println("[UiBridge] onDialogShown 失败: " + t);
            }
        }
    }

    public static void dialogDismissed(Dialog dialog) {
        Listener l = listener;
        if (l != null) {
            try {
                l.onDialogDismissed(dialog);
            } catch (Throwable t) {
                System.err.println("[UiBridge] onDialogDismissed 失败: " + t);
            }
        }
    }
}
