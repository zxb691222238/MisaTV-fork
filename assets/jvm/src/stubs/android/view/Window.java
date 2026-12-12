package android.view;

import android.graphics.drawable.Drawable;

/**
 * 桌面端 Window stub。
 *
 * <p>在原 stub（setFlags / setFormat / addFlags / getDecorView）基础上补齐加固壳配置中心
 * 弹对话框时用到的窗口设置方法（布局 / 背景 / 软键盘 / 状态栏 / 属性）。全部为空实现：
 * 桌面没有真实窗口，渲染由 Flutter 侧接管。
 */
public class Window {

    public Window() {}

    public void setFlags(int flags, int mask) {}

    public void setFormat(int format) {}

    public void addFlags(int flags) {}

    public void clearFlags(int flags) {}

    public View getDecorView() {
        return new View();
    }

    public void setLayout(int width, int height) {}

    public void setBackgroundDrawable(Drawable drawable) {}

    public void setSoftInputMode(int mode) {}

    public void setStatusBarColor(int color) {}

    public void setNavigationBarColor(int color) {}

    public void setNavigationBarContrastEnforced(boolean enforced) {}
}
