package android.graphics;

/** 桌面端 Path stub（wex 配置中心绘制时用到；原 stub 缺此类）。只记录几何、不实际光栅化。 */
public class Path {

    public enum FillType {
        WINDING,
        EVEN_ODD,
        INVERSE_WINDING,
        INVERSE_EVEN_ODD,
    }

    public Path() {}

    public Path(Path other) {}

    public void reset() {}

    public void rewind() {}

    public void close() {}

    public void moveTo(float x, float y) {}

    public void lineTo(float x, float y) {}

    public void quadTo(float x1, float y1, float x2, float y2) {}

    public void cubicTo(float x1, float y1, float x2, float y2, float x3, float y3) {}

    public void arcTo(float x1, float y1, float x2, float y2, float radius) {}

    public void addRect(float left, float top, float right, float bottom) {}

    public void addRect(RectF rect) {}

    public void addCircle(float x, float y, float radius) {}

    public void addRoundRect(float left, float top, float right, float bottom, float rx, float ry) {}

    public void addPath(Path src) {}

    public void setFillType(FillType type) {}

    public FillType getFillType() {
        return FillType.WINDING;
    }

    public boolean isEmpty() {
        return true;
    }

    public void transform(Matrix matrix) {}

    public void offset(float dx, float dy) {}
}
