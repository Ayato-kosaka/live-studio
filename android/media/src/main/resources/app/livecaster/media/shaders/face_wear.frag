// 飾りの絵に、その場の光の強さと色を掛ける。元は透明度を掛け終えた色。
precision mediump float;
uniform sampler2D uSource;
uniform vec4 uLight;
in highp vec2 vTex;
in mediump float vFacing;
out vec4 oColor;

#include "color.glsl"

void main() {
    vec4 t = texture(uSource, vTex);
    vec3 c = t.a > 0.0 ? clamp(t.rgb / t.a * uLight.rgb, 0.0, 1.0) : vec3(0.0);
    float a = t.a * uLight.a * vFacing;
    oColor = vec4(graded(c) * a, a);
}
