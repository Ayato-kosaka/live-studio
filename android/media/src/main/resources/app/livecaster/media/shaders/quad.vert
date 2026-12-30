// 頂点の配列を持たず、番号だけから四角を作る。p は貼り付けの中の位置で、左下が (0, 0)。
uniform mat4 uMvp;
uniform mat4 uTex;
out highp vec2 vTex;
out highp vec2 vLayer;

void main() {
    vec2 p = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
    vLayer = p;
    vTex = (uTex * vec4(p, 0.0, 1.0)).xy;
    gl_Position = uMvp * vec4(p, 0.0, 1.0);
}
