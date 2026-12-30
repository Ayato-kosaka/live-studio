// 飾り。aMoving は顔の中の位置（xy）と、こちらを向いている割合（z）。
layout(location = 0) in highp vec3 aMoving;
layout(location = 1) in highp vec2 aFixed;
uniform mat4 uMvp;
out highp vec2 vTex;
out mediump float vFacing;

void main() {
    vTex = aFixed;
    vFacing = aMoving.z;
    gl_Position = uMvp * vec4(aMoving.xy, 0.0, 1.0);
}
