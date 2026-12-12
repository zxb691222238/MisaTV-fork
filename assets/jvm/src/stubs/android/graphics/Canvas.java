package android.graphics;

/**
 * 桌面端 Canvas stub。
 *
 * <p>原 stub 只有 {@code Canvas()} / {@code Canvas(Bitmap)} / {@code drawColor(int)}，wex 配置
 * 中心画二维码时用到的 {@code drawBitmap} / {@code drawRect} / {@code drawText} 等全部缺失
 * （调用即 {@code NoSuchMethodError}）。这里补齐绘制 API：全部空实现（不真正光栅化），
 * 保证绘制代码能跑完；需要显示的图由 {@link Bitmap} 的像素缓冲 + 桥接层传给 Flutter。
 */
public class Canvas {

    private Bitmap target;
    private int width;
    private int height;

    public Canvas() {}

    public Canvas(Bitmap bitmap) {
        this.target = bitmap;
        if (bitmap != null) {
            this.width = bitmap.getWidth();
            this.height = bitmap.getHeight();
        }
    }

    public int getWidth() {
        return width;
    }

    public int getHeight() {
        return height;
    }

    public void setBitmap(Bitmap bitmap) {
        this.target = bitmap;
        if (bitmap != null) {
            this.width = bitmap.getWidth();
            this.height = bitmap.getHeight();
        }
    }

    public void drawColor(int color) {
        if (target != null) target.eraseColor(color);
    }

    public void drawColor(int color, Object mode) {
        drawColor(color);
    }

    public void drawPaint(Paint paint) {}

    public void drawBitmap(Bitmap bitmap, float left, float top, Paint paint) {}

    public void drawBitmap(Bitmap bitmap, float left, float top) {
        drawBitmap(bitmap, left, top, null);
    }

    public void drawBitmap(Bitmap bitmap, Rect src, RectF dst, Paint paint) {}

    public void drawBitmap(Bitmap bitmap, Rect src, Rect dst, Paint paint) {}

    public void drawBitmap(Bitmap bitmap, Matrix matrix, Paint paint) {}

    public void drawRect(float left, float top, float right, float bottom, Paint paint) {}

    public void drawRect(Rect rect, Paint paint) {}

    public void drawRect(RectF rect, Paint paint) {}

    public void drawRoundRect(float left, float top, float right, float bottom, float rx, float ry, Paint paint) {}

    public void drawRoundRect(RectF rect, float rx, float ry, Paint paint) {}

    public void drawOval(float left, float top, float right, float bottom, Paint paint) {}

    public void drawOval(RectF rect, Paint paint) {}

    public void drawOval(Rect rect, Paint paint) {}

    public void drawCircle(float cx, float cy, float radius, Paint paint) {}

    public void drawArc(float left, float top, float right, float bottom, float startAngle, float sweepAngle, boolean useCenter, Paint paint) {}

    public void drawLine(float startX, float startY, float stopX, float stopY, Paint paint) {}

    public void drawLines(float[] pts, Paint paint) {}

    public void drawPoints(float[] pts, Paint paint) {}

    public void drawPath(Path path, Paint paint) {}

    public void drawText(String text, float x, float y, Paint paint) {}

    public void drawText(CharSequence text, int start, int end, float x, float y, Paint paint) {}

    public void drawTextOnPath(String text, Path path, float hOffset, float vOffset, Paint paint) {}

    public int save() {
        return 0;
    }

    public int saveLayer(RectF bounds, Paint paint) {
        return 0;
    }

    public void restore() {}

    public void restoreToCount(int saveCount) {}

    public int getSaveCount() {
        return 0;
    }

    public void translate(float dx, float dy) {}

    public void scale(float sx, float sy) {}

    public void rotate(float degrees) {}

    public void rotate(float degrees, float px, float py) {}

    public void skew(float sx, float sy) {}

    public void concat(Matrix matrix) {}

    public void setMatrix(Matrix matrix) {}

    public Matrix getMatrix() {
        return new Matrix();
    }

    public boolean clipRect(float left, float top, float right, float bottom) {
        return true;
    }

    public boolean clipRect(Rect rect) {
        return true;
    }

    public boolean clipRect(RectF rect) {
        return true;
    }

    public boolean clipPath(Path path) {
        return true;
    }

    public Rect getClipBounds() {
        return new Rect(0, 0, width, height);
    }

    public boolean quickReject(RectF rect) {
        return false;
    }
}
