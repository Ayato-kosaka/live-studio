// 美肌の下ごしらえ。縮めた解像度で1回だけ通し、境界を残すぼかしを rgb に、肌らしさを a に書く。
// 顔の検出に頼らない。肌らしさも境界の重みも、しきい値で切らず連続の重みにする（切ると境目が見え、ちらつく）。
precision mediump float;
#if EXTERNAL
uniform samplerExternalOES uSource;
#else
uniform sampler2D uSource;
#endif
// 出力の1画素ぶんの動きを、元の絵の座標に直したもの。回転・反転を含む。
uniform highp vec2 uStepX;
uniform highp vec2 uStepY;
in highp vec2 vTex;
out vec4 oColor;

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

// 2重の輪（内側は半径2.2、外側は5）。TAPS=8 なら外側だけを使う。
const vec2 RING[8] = vec2[8](
    vec2(1.0, 0.0), vec2(0.7071, 0.7071), vec2(0.0, 1.0), vec2(-0.7071, 0.7071),
    vec2(-1.0, 0.0), vec2(-0.7071, -0.7071), vec2(0.0, -1.0), vec2(0.7071, -0.7071));

void tap(vec2 offset, float spatial, float centerLuma, inout vec3 sum, inout float weight) {
    vec3 c = texture(uSource, vTex + offset.x * uStepX + offset.y * uStepY).rgb;
    float d = (dot(c, LUMA) - centerLuma) * 9.0;
    float w = spatial * exp(-d * d);
    sum += c * w;
    weight += w;
}

// 肌らしさ。明るさを見ず色味だけで決めるので、明るい肌にも濃い肌にも効く。
float skin(vec3 c) {
    float cb = dot(c, vec3(-0.1146, -0.3854, 0.5)) + 0.5;
    float cr = dot(c, vec3(0.5, -0.4542, -0.0458)) + 0.5;
    vec2 d = (vec2(cb, cr) - vec2(0.42, 0.585)) / 0.09;
    return exp(-dot(d, d));
}

void main() {
    vec3 center = texture(uSource, vTex).rgb;
    float luma = dot(center, LUMA);
    vec3 sum = center;
    float weight = 1.0;
    for (int i = 0; i < 8; i++) {
        tap(RING[i] * 5.0, 0.6, luma, sum, weight);
#if TAPS > 8
        tap(RING[i] * 2.2, 0.9, luma, sum, weight);
#endif
    }
    vec3 smoothed = sum / weight;
    oColor = vec4(smoothed, skin(smoothed));
}
