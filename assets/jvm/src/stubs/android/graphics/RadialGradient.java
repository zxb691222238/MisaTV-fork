package android.graphics;

/** 桌面端 RadialGradient stub（wex 配置中心画径向渐变时用到；原 stub 缺此类）。 */
public class RadialGradient extends Shader {

    public RadialGradient(float centerX, float centerY, float radius, int centerColor, int edgeColor) {}

    public RadialGradient(
        float centerX,
        float centerY,
        float radius,
        int centerColor,
        int edgeColor,
        TileMode tile
    ) {}

    public RadialGradient(float centerX, float centerY, float radius, int[] colors, float[] positions) {}

    public RadialGradient(
        float centerX,
        float centerY,
        float radius,
        int[] colors,
        float[] positions,
        TileMode tile
    ) {}
}
