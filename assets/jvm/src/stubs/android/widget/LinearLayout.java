package android.widget;

import android.content.Context;
import android.util.AttributeSet;
import android.view.View;
import android.view.ViewGroup;

/**
 * 桌面端 LinearLayout stub。
 *
 * <p>原 stub 的嵌套 {@code LayoutParams} 继承的是 {@code View.LayoutParams}（真实 Android
 * 应继承 {@code ViewGroup.LayoutParams}），且**缺 {@code (int,int,float)} 构造器** ——
 * aowu {@code AiBot} 搭对话框时正是 {@code new LinearLayout.LayoutParams(w,h,weight)}，
 * 一调就 {@code NoSuchMethodError}。这里改正继承关系并补齐构造器，同时保存
 * orientation / gravity 供渲染层读取。
 */
public class LinearLayout extends ViewGroup {

    public static final int HORIZONTAL = 0;
    public static final int VERTICAL = 1;

    public static class LayoutParams extends ViewGroup.LayoutParams {
        public static final int WRAP_CONTENT = -2;
        public static final int MATCH_PARENT = -1;

        public float weight;
        public int gravity;

        public LayoutParams(int width, int height) {
            super(width, height);
        }

        public LayoutParams(int width, int height, float weight) {
            super(width, height);
            this.weight = weight;
        }

        public LayoutParams(Context c, AttributeSet attrs) {
            super(0, 0);
        }

        public LayoutParams(View.LayoutParams source) {
            super(source == null ? 0 : source.width, source == null ? 0 : source.height);
        }

        public void setMargins(int left, int top, int right, int bottom) {}

        public int getMarginStart() {
            return 0;
        }

        public int getMarginEnd() {
            return 0;
        }
    }

    private int orientation = HORIZONTAL;
    private int gravity = 0;
    private boolean baselineAligned = true;
    private float weightSum = 0f;

    public LinearLayout(Context context) {
        super(context);
    }

    public LinearLayout(Context context, AttributeSet attrs) {
        super(context, attrs);
    }

    public void setOrientation(int orientation) {
        this.orientation = orientation;
    }

    public int getOrientation() {
        return orientation;
    }

    public void setGravity(int gravity) {
        this.gravity = gravity;
    }

    public int getGravity() {
        return gravity;
    }

    public void setBaselineAligned(boolean baselineAligned) {
        this.baselineAligned = baselineAligned;
    }

    public boolean isBaselineAligned() {
        return baselineAligned;
    }

    public void setWeightSum(float weightSum) {
        this.weightSum = weightSum;
    }

    public float getWeightSum() {
        return weightSum;
    }

    public void setDividerSoundsEnabled(boolean enabled) {}

    /** 加固壳直接调用 onMeasure（父类 measure 是 final 空实现）；这里给个空实现避免缺方法。 */
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {}
}
