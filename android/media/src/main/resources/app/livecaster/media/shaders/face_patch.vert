// 顔のまわりの格子。出す場所は動かさず、元の絵のどこを見るかをずらす。
layout(location = 0) in highp vec2 aMoving;
layout(location = 1) in highp vec2 aFixed;
uniform mat4 uMvp;
uniform mat4 uTex;
uniform vec4 uBox;
out highp vec2 vTex;
out highp vec2 vFace;
out highp vec2 vPlace;
out highp vec2 vMap;

void main() {
    highp vec2 from = aFixed + aMoving;
    vPlace = aFixed;
    vFace = from;
    vTex = (uTex * vec4(from, 0.0, 1.0)).xy;
    vec2 m = (from - uBox.xy) / uBox.zw;
    vMap = vec2(m.x, 1.0 - m.y);
    gl_Position = uMvp * vec4(aFixed, 0.0, 1.0);
}
