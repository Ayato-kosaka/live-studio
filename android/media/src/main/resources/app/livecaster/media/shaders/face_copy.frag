// 顔のまわりを、傾きを戻して小さく写す。点を探す用の絵と、肌の下ごしらえの両方に使う。
precision mediump float;
#if EXTERNAL
uniform samplerExternalOES uSource;
#else
uniform sampler2D uSource;
#endif
// 出力の1画素ぶんの動きを、元の絵の座標に直したもの。
uniform highp vec2 uStepX;
uniform highp vec2 uStepY;
in highp vec2 vTex;
out vec4 oColor;

void main() {
    // 縮めるときに画素を飛ばさないよう、出力の1画素の中を4か所読む。
    vec3 c = texture(uSource, vTex + 0.25 * (uStepX + uStepY)).rgb
        + texture(uSource, vTex + 0.25 * (uStepX - uStepY)).rgb
        + texture(uSource, vTex - 0.25 * (uStepX - uStepY)).rgb
        + texture(uSource, vTex - 0.25 * (uStepX + uStepY)).rgb;
    oColor = vec4(c * 0.25, 1.0);
}
