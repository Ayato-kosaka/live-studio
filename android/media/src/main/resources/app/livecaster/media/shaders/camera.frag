// カメラの1枚。要らない計算は、組み立てるときに丸ごと外す（BEAUTY・COLOR・ROUNDED）。
precision mediump float;
#if EXTERNAL
uniform samplerExternalOES uSource;
#else
uniform sampler2D uSource;
#endif
uniform float uOpacity;
#if BEAUTY
uniform sampler2D uSmooth;
uniform float uStrength;
#endif
#if COLOR
uniform mat4 uColor;
uniform float uLift;
#endif
#if ROUNDED
uniform highp vec2 uSize;
uniform highp float uRadius;
#endif
in highp vec2 vTex;
in highp vec2 vLayer;
out vec4 oColor;

void main() {
    vec3 c = texture(uSource, vTex).rgb;
#if BEAUTY
    vec4 s = texture(uSmooth, vLayer);
    float d = dot(c - s.rgb, vec3(0.2126, 0.7152, 0.0722)) * 6.0;
    // 目・眉・髪のように元とぼかしが大きく違うところは、元のまま残す。
    c = mix(c, s.rgb, uStrength * s.a * exp(-d * d));
#endif
#if COLOR
    c = clamp((uColor * vec4(c, 1.0)).rgb, 0.0, 1.0);
    // 白と黒を動かさずに中間だけを持ち上げる。白飛びを増やさない。
    c += uLift * c * (1.0 - c);
#endif
    float a = uOpacity;
#if ROUNDED
    highp vec2 q = abs(vLayer - 0.5) * uSize - (uSize * 0.5 - uRadius);
    highp float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uRadius;
    a *= clamp(0.5 - outside, 0.0, 1.0);
#endif
    oColor = vec4(c * a, a);
}
