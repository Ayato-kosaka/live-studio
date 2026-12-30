// カメラの1枚。要らない計算は、組み立てるときに丸ごと外す（COLOR・LUT・ROUNDED）。
precision mediump float;
#if EXTERNAL
uniform samplerExternalOES uSource;
#else
uniform sampler2D uSource;
#endif
uniform float uOpacity;
#if ROUNDED
uniform highp vec2 uSize;
uniform highp float uRadius;
#endif
in highp vec2 vTex;
in highp vec2 vLayer;
out vec4 oColor;

#include "color.glsl"

void main() {
    vec3 c = graded(texture(uSource, vTex).rgb);
    float a = uOpacity;
#if ROUNDED
    highp vec2 q = abs(vLayer - 0.5) * uSize - (uSize * 0.5 - uRadius);
    highp float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uRadius;
    a *= clamp(0.5 - outside, 0.0, 1.0);
#endif
    oColor = vec4(c * a, a);
}
