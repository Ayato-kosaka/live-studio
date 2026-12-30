// カメラの1枚と顔のまわりで、同じ色の計算を使う。
#if COLOR
uniform mat4 uColor;
uniform float uLift;
#endif
#if LUT
uniform mediump sampler3D uCube;
uniform float uCubeAmount;
#endif

vec3 graded(vec3 c) {
#if COLOR
    c = clamp((uColor * vec4(c, 1.0)).rgb, 0.0, 1.0);
    // 白と黒を動かさずに中間だけを持ち上げる。白飛びを増やさない。
    c += uLift * c * (1.0 - c);
#endif
#if LUT
    c = mix(c, texture(uCube, c * (32.0 / 33.0) + 0.5 / 33.0).rgb, uCubeAmount);
#endif
    return c;
}
