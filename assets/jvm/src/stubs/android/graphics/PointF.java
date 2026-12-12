package android.graphics;

/** 桌面端 PointF stub（wex 配置中心绘制时用到；原 stub 缺此类）。 */
public class PointF {
    public float x;
    public float y;

    public PointF() {}

    public PointF(float x, float y) {
        this.x = x;
        this.y = y;
    }

    public PointF(PointF p) {
        this(p.x, p.y);
    }

    public void set(float x, float y) {
        this.x = x;
        this.y = y;
    }

    public void offset(float dx, float dy) {
        x += dx;
        y += dy;
    }

    public float length() {
        return (float) Math.sqrt(x * x + y * y);
    }

    @Override
    public String toString() {
        return "PointF(" + x + ", " + y + ")";
    }
}
