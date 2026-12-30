// 肌のむらを取り出すための、広いぼかし。肌の上だけを平均し、髪・目・唇・背景の色を混ぜない。縦と横の2回に分ける。
precision mediump float;
uniform sampler2D uSource;
uniform sampler2D uMask;
uniform highp vec2 uStepX;
// 明るさの差をどこまで同じ肌とみなすか。暗い絵では狭くする。
uniform float uReach;
in highp vec2 vTex;
out vec4 oColor;

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

void main() {
    vec3 center = texture(uSource, vTex).rgb;
    float y = dot(center, LUMA);
    vec3 sum = center * 0.02;
    float weight = 0.02;
    for (int i = -6; i <= 6; i++) {
        highp vec2 at = vTex + float(i) * uStepX;
        vec3 c = texture(uSource, at).rgb;
        float d = (dot(c, LUMA) - y) * uReach;
        float s = float(i) / 3.4;
        float w = texture(uMask, at).r * exp(-0.5 * s * s - d * d);
        sum += c * w;
        weight += w;
    }
    oColor = vec4(sum / weight, 1.0);
}
