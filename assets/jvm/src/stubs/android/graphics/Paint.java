package android.graphics;

/** 桌面端 Paint stub（wex 配置中心画二维码 / 文字时用到；原 stub 缺此类）。 */
public class Paint {

    public enum Style {
        FILL,
        STROKE,
        FILL_AND_STROKE,
    }

    public enum Align {
        LEFT,
        CENTER,
        RIGHT,
    }

    public enum Cap {
        BUTT,
        ROUND,
        SQUARE,
    }

    public enum Join {
        MITER,
        ROUND,
        BEVEL,
    }

    public static class FontMetrics {
        public float top;
        public float ascent;
        public float descent;
        public float bottom;
        public float leading;
    }

    private int color = 0xFF000000;
    private Style style = Style.FILL;
    private Align align = Align.LEFT;
    private Cap cap = Cap.BUTT;
    private float strokeWidth = 0f;
    private float textSize = 12f;
    private boolean antiAlias = true;

    public Paint() {}

    public Paint(int flags) {}

    public Paint(Paint other) {}

    public int getColor() {
        return color;
    }

    public void setColor(int color) {
        this.color = color;
    }

    public void setARGB(int a, int r, int g, int b) {
        color = (a << 24) | (r << 16) | (g << 8) | b;
    }

    public Style getStyle() {
        return style;
    }

    public void setStyle(Style style) {
        this.style = style;
    }

    public Align getTextAlign() {
        return align;
    }

    public void setTextAlign(Align align) {
        this.align = align;
    }

    public Cap getStrokeCap() {
        return cap;
    }

    public void setStrokeCap(Cap cap) {
        this.cap = cap;
    }

    public void setStrokeJoin(Join join) {}

    public float getStrokeWidth() {
        return strokeWidth;
    }

    public void setStrokeWidth(float width) {
        this.strokeWidth = width;
    }

    public float getTextSize() {
        return textSize;
    }

    public void setTextSize(float size) {
        this.textSize = size;
    }

    public boolean isAntiAlias() {
        return antiAlias;
    }

    public void setAntiAlias(boolean antiAlias) {
        this.antiAlias = antiAlias;
    }

    public void setDither(boolean dither) {}

    public void setAlpha(int alpha) {}

    public int getAlpha() {
        return (color >>> 24);
    }

    public void setXfermode(Object xfermode) {}

    public void setShader(Object shader) {}

    public void setColorFilter(Object filter) {}

    public void setPathEffect(Object effect) {}

    public void setTypeface(Typeface typeface) {}

    public Typeface getTypeface() {
        return null;
    }

    /** 桌面端不排版：按字号估宽，够调用方做布局即可。 */
    public float measureText(String text) {
        return text == null ? 0f : text.length() * textSize * 0.5f;
    }

    public float measureText(CharSequence text, int start, int end) {
        return text == null ? 0f : (end - start) * textSize * 0.5f;
    }

    public FontMetrics getFontMetrics() {
        FontMetrics fm = new FontMetrics();
        fm.ascent = -textSize;
        fm.descent = textSize * 0.3f;
        fm.top = fm.ascent;
        fm.bottom = fm.descent;
        fm.leading = textSize * 0.1f;
        return fm;
    }

    public float descent() {
        return textSize * 0.3f;
    }

    public float ascent() {
        return -textSize;
    }
}
