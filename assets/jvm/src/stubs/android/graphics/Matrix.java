package android.graphics;

/** 桌面端 Matrix stub（wex 配置中心绘制变换时用到；原 stub 缺此类）。 */
public class Matrix {

    public Matrix() {}

    public Matrix(Matrix other) {}

    public void reset() {}

    public void set(Matrix other) {}

    public boolean isIdentity() {
        return true;
    }

    public void setTranslate(float dx, float dy) {}

    public void setScale(float sx, float sy) {}

    public void setRotate(float degrees) {}

    public void postTranslate(float dx, float dy) {}

    public void postScale(float sx, float sy) {}

    public void postRotate(float degrees) {}

    public void preTranslate(float dx, float dy) {}

    public void preScale(float sx, float sy) {}

    public void preRotate(float degrees) {}

    public boolean invert(Matrix inverse) {
        return true;
    }

    public void mapPoints(float[] pts) {}

    public void mapRect(RectF rect) {}
}
