package android.graphics.drawable;

/**
 * 桌面端 StateListDrawable stub。
 *
 * <p>加固壳配置中心给按钮 / 开关设置状态背景时用到；原 stub 没有这个类。这里只保存状态与
 * 对应 Drawable（渲染层不消费），避免 {@code NoClassDefFoundError}。
 */
public class StateListDrawable extends Drawable {

    public StateListDrawable() {}

    public void addState(int[] stateSet, Drawable drawable) {}

    public void setEnterFadeDuration(int ms) {}

    public void setExitFadeDuration(int ms) {}
}
