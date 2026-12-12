package android.graphics;

/** 桌面端 Shader stub（渐变基类；原 stub 缺此类）。 */
public class Shader {

    public enum TileMode {
        CLAMP,
        REPEAT,
        MIRROR,
    }

    public Shader() {}

    public Matrix getLocalMatrix() {
        return new Matrix();
    }

    public void setLocalMatrix(Matrix localMatrix) {}
}
