// どこに何を効かせるかを、いまの顔の形に合わせて描く。横顔の向こう側へ回り込む所は、だんだん弱める。
precision mediump float;
uniform sampler2D uRegion0;
uniform sampler2D uRegion1;
uniform sampler2D uRegion2;
uniform sampler2D uRegion3;
// 1 なら目と口の内側。
uniform float uInside;
in highp vec2 vTex;
in mediump float vFacing;
layout(location = 0) out vec4 oSkin;
layout(location = 1) out vec4 oLight;
layout(location = 2) out vec4 oLip;
layout(location = 3) out vec4 oEye;

void main() {
    if (uInside > 0.5) {
        oSkin = vec4(0.0);
        oLight = vec4(0.0, 0.0, 0.0, 1.0);
        oLip = vec4(0.0);
        oEye = vec4(0.0);
        return;
    }
    if (!gl_FrontFacing) discard;
    float front = vFacing;
    oSkin = texture(uRegion0, vTex) * front;
    oLight = vec4(texture(uRegion1, vTex).rgb * front, 0.0);
    oLip = texture(uRegion2, vTex) * front;
    oEye = texture(uRegion3, vTex) * front;
}
