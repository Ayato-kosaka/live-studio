// 画像・文字・ウィジェットと、合成済みの画の写し。元は透明度を掛け終えた色（premultiplied）。
precision mediump float;
#if EXTERNAL
uniform samplerExternalOES uSource;
#else
uniform sampler2D uSource;
#endif
uniform float uOpacity;
in highp vec2 vTex;
out vec4 oColor;

void main() {
    oColor = texture(uSource, vTex) * uOpacity;
}
