// 顔の網を、顔のまわりの四角（uBox: 左・上・幅・高さ）いっぱいに描く。aMoving の z は、こちらを向いている割合。
layout(location = 0) in highp vec3 aMoving;
layout(location = 1) in highp vec2 aFixed;
uniform vec4 uBox;
out highp vec2 vTex;
out mediump float vFacing;

void main() {
    vTex = aFixed;
    vFacing = aMoving.z;
    vec2 p = (aMoving.xy - uBox.xy) / uBox.zw;
    gl_Position = vec4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
}
