// 顔のまわりの仕上げ。形・肌・メイク・色を、1回の描画でまとめて掛ける（SKIN・MAKEUP・COLOR・LUT は、使わなければ計算ごと外す）。
precision mediump float;
uniform sampler2D uSource;
in highp vec2 vTex;
in highp vec2 vFace;
in highp vec2 vPlace;
in highp vec2 vMap;
// ほかの顔の中心（xy）と大きさの比（z）。近い方の顔が、その画素を受け持つ。
uniform highp vec4 uOther0;
uniform highp vec4 uOther1;
out vec4 oColor;

#include "color.glsl"

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

#if SKIN || MAKEUP
uniform sampler2D uTile;
uniform sampler2D uSoft;
uniform sampler2D uMapSkin;
uniform sampler2D uMapLight;
uniform vec4 uSkinTone;    // 肌の色の実測・その明るさ
uniform float uStrength;
#endif
#if SKIN
uniform vec4 uCare;        // なめらか・明るさ・血色・つや
uniform vec4 uLines;       // くま・ほうれい線・歯・目
uniform vec4 uForm;        // 立体感・鼻筋の光・口より下かの境目・口が隠れていない割合
#endif
#if MAKEUP
uniform sampler2D uMapLip;
uniform sampler2D uMapEye;
uniform vec4 uLip;         // 色・濃さ
uniform vec4 uLipLook;     // 内側の濃さ・つや・いまの唇の明るさ・（空き）
uniform vec4 uCheek;
uniform vec4 uBrow;
uniform vec4 uShadow;
uniform vec4 uDeep;
uniform vec4 uLiner;
uniform vec4 uEyeLook;     // きらめき・涙袋・左右の目が隠れていない割合
#endif

float luma(vec3 c) { return dot(c, LUMA); }

#if SKIN
// 首や耳の肌。顔だけ明るくなって首と色が分かれないよう、色みが顔の肌に近い所へ、輪郭の外でも弱く効かせる。
float bodySkin(vec3 c) {
    vec3 a = c / max(0.05, c.r + c.g + c.b);
    vec3 b = uSkinTone.rgb / max(0.05, uSkinTone.r + uSkinTone.g + uSkinTone.b);
    vec2 d = (a.rg - b.rg) / 0.045;
    float near = exp(-dot(d, d)) * smoothstep(0.25, 0.55, luma(c) / uSkinTone.a);
    vec2 p = abs(vPlace - vec2(0.0, 0.35)) / vec2(0.75, 1.0);
    return near * (1.0 - smoothstep(0.55, 1.0, max(p.x, p.y)));
}
#endif

#if SKIN || MAKEUP
// 粗いぼかし（uSoft）を、髪と肌の境目で階段にせずに読む。まわりの4つのうち、その画素と明るさの近い側だけを使う。
vec3 softAt(vec3 like) {
    vec3 sum = vec3(0.0);
    float weight = 0.0;
    float y = luma(like);
    float reach = 5.0 / max(0.12, uSkinTone.a);
    for (int i = 0; i < 4; i++) {
        vec2 to = vec2(i < 2 ? -1.0 : 1.0, (i == 0 || i == 2) ? -1.0 : 1.0) * 0.0045;
        vec3 s = texture(uSoft, vMap + to).rgb;
        float d = (luma(s) - y) * reach;
        float w = exp(-d * d) + 0.002;
        sum += s * w;
        weight += w;
    }
    return sum / weight;
}
#endif

vec3 face(vec3 c) {
#if SKIN || MAKEUP
    vec2 edge = min(vMap, 1.0 - vMap);
    float inBox = smoothstep(0.0, 0.03, min(edge.x, edge.y)) * uStrength;
    vec3 tile = texture(uTile, vMap).rgb;
    vec3 soft = softAt(tile);
    vec4 skinMap = texture(uMapSkin, vMap) * inBox;
    float light = uSkinTone.a / 0.72;
#endif
#if SKIN
    // 手やマイクが口の前にあるときは、口から下に何もしない。
    float shown = mix(1.0, uForm.w, smoothstep(uForm.z - 0.06, uForm.z + 0.02, vFace.y));
    skinMap *= shown;
    // 前髪やひげ・めがねの上では弱める。肌の実測と、明るさか色みが大きく違う所。
    vec3 q = (soft / max(luma(soft), 0.03) - uSkinTone.rgb / uSkinTone.a);
    float like = exp(-dot(q, q) * 5.0) * smoothstep(0.18, 0.45, luma(soft) / uSkinTone.a);
    float skin = skinMap.r * like;

    // むらと質感を太さで分ける。写し（tile）を狭くならした mid より太いものがむら・にきび跡、細いものが毛穴と小じわ。
    vec3 band = tile - soft;
    vec3 fine = c - tile;
    vec3 mid = tile;
    float rough = abs(luma(band));
    for (int i = 0; i < 4; i++) {
        vec3 t = texture(uTile, vMap + vec2(i < 2 ? -0.006 : 0.006, (i == 0 || i == 2) ? -0.006 : 0.006)).rgb;
        mid += t;
        rough += abs(luma(t - soft));
    }
    mid /= 5.0;
    // 口のまわりのひげと剃り跡。細かい明暗が多いか、肌より暗く沈んだ所。ならすと毛が溶けて、あざのように見える。
    float sunk = max(0.0, 0.88 - luma(soft) / uSkinTone.a);
    float beard = smoothstep(0.035, 0.085, rough / (5.0 * uSkinTone.a) + 0.16 * sunk) * smoothstep(uForm.z - 0.08, uForm.z, vFace.y);
    // 生え際・めがねの縁のような強い境目は、肌のむらではないので触らない。
    float edges = smoothstep(0.10, 0.22, abs(luma(fine)) / uSkinTone.a) + smoothstep(0.16, 0.34, abs(luma(band)) / uSkinTone.a);
    float k = uCare.x * skin * (1.0 - min(edges, 1.0)) * (1.0 - 0.85 * beard);
    c -= (mid - soft) * k * 0.96 + (tile - mid) * k * 0.62 + fine * k * (0.08 + 0.17 * uCare.x);

    // くま・ほうれい線。まわりの肌より暗いぶんだけ持ち上げる。明るければ何もしない。
    // 見比べる先も肌の上だけにする。輪郭のそばで、うしろの明るい背景を拾わないように。
    vec2 below = vMap - vec2(0.0, 0.085);
    vec3 cheek = texture(uSoft, below).rgb;
    c += clamp(cheek * 0.985 - soft, 0.0, 0.16) * skinMap.g * texture(uMapSkin, below).r * uLines.x * 0.9;
    vec2 aside = vec2(0.055, 0.03);
    float w0 = texture(uMapSkin, vMap + aside).r;
    float w1 = texture(uMapSkin, vMap - aside).r;
    vec3 around = (texture(uSoft, vMap + aside).rgb * w0 + texture(uSoft, vMap - aside).rgb * w1) / max(w0 + w1, 0.01);
    c += clamp(around - soft, 0.0, 0.16) * skinMap.b * min(w0 + w1, 1.0) * uLines.y * 0.95 * (1.0 - beard);

    // 顔と、つながって見える首・耳へ。
    float body = max(skin, 0.85 * bodySkin(c) * uStrength);
    // 色ごとに持ち上げると、濃い肌では赤みが抜けて灰色に寄る。暗い所ほど、色の比を保って持ち上げる。
    float depth = luma(c);
    vec3 lifted = c + uCare.y * (uCare.y > 0.0 ? 0.62 : 0.55) * c * (1.0 - mix(vec3(depth), c, smoothstep(0.35, 0.75, depth)));
    vec3 rosy = uCare.z > 0.0
        ? vec3(1.0, 1.0, 1.0) + uCare.z * vec3(0.045, -0.040, 0.012)
        : vec3(1.0, 1.0, 1.0) - uCare.z * vec3(-0.01, -0.085, -0.17);
    c = mix(c, lifted * rosy, body);

    // 立体感。影は肌の色を深くし、光は明るくする。
    vec4 form = texture(uMapLight, vMap) * inBox * shown;
    vec3 deepSkin = vec3(0.80, 0.70, 0.66);
    c *= mix(vec3(1.0), deepSkin, form.r * uForm.x * 0.75 * like);
    c *= mix(vec3(1.0), vec3(0.90, 0.85, 0.83), form.b * max(uForm.x * 0.8, uForm.y));
    c += (1.0 - c) * c * form.g * max(uForm.x, uForm.y) * 0.40;

    // つや。もともと光の当たっている所を中心に、白でなく肌の明るい色を足す。
    float lit = smoothstep(0.80, 1.25, luma(soft) / uSkinTone.a);
    c = 1.0 - (1.0 - c) * (1.0 - skinMap.a * uCare.w * (0.25 + 0.75 * lit) * light * vec3(0.30, 0.27, 0.25));

    // 白目と歯。色が薄くて明るい所だけ。
    float y = luma(c);
    float gray = 1.0 - smoothstep(0.10, 0.34, (max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b))) / max(y, 0.05));
    float mouth = step(uForm.z, vFace.y);
    float white = form.a * gray * smoothstep(0.42, 0.75, y / uSkinTone.a);
    float amount = white * mix(uLines.w * 0.8, uLines.z, mouth);
    c = mix(c, vec3(y) * vec3(1.0, 0.995, 0.985), amount * 0.65);
    c += amount * 0.42 * c * (1.0 - c);
    // 瞳は明暗の差を広げる。
    float iris = form.a * (1.0 - mouth) * uLines.w * (1.0 - white);
    c = clamp(c + (c - tile) * 0.7 * iris + (tile - soft * 0.35) * 0.10 * iris, 0.0, 1.0);
#endif
#if MAKEUP
    // 暗い肌と暗い照明は見分けられないので、色を沈めすぎない。
    float exposure = pow(light, 0.6);
    vec4 lipMap = texture(uMapLip, vMap) * inBox;
    float seen = mix(uEyeLook.z, uEyeLook.w, smoothstep(-0.06, 0.06, vFace.x));
    vec4 eyeMap = texture(uMapEye, vMap) * inBox * seen;
    lipMap.a *= seen;
    float shade = luma(c);

    // 頬。肌の明暗を残して色みだけを寄せる。
    vec3 qc = soft / max(luma(soft), 0.03) - uSkinTone.rgb / uSkinTone.a;
    lipMap.b *= exp(-dot(qc, qc) * 5.0) * smoothstep(0.18, 0.45, luma(soft) / uSkinTone.a);
    vec3 blush = uCheek.rgb / max(luma(uCheek.rgb), 0.05);
    c = mix(c, shade * blush * 0.985 + 0.015, lipMap.b * uCheek.a * 0.50);

    // 唇。もとの明暗を目当ての色に移す。
    float inner = mix(1.0, 0.35 + 0.65 * lipMap.g / max(lipMap.r, 0.05), uLipLook.x);
    float relief = clamp(luma(c) / uLipLook.z, 0.0, 2.2);
    vec3 lip = uLip.rgb * exposure * mix(1.0, relief, 0.85);
    lip += uLipLook.y * exposure * vec3(0.55, 0.50, 0.50) * smoothstep(1.08, 1.75, relief);
    c = mix(c, lip, lipMap.r * uLip.a * clamp(inner, 0.0, 1.0));

    // まゆ・まぶた・目のきわ。肌に色を重ねて沈める。
    // まゆは、いま生えている所に沿わせる。点から決めた形だけで塗ると、まゆの細い人・剃った人で二重になる。
    if (lipMap.a * uBrow.a > 0.002) {
        float skinY = max(luma(soft), 0.05);
        float near = 0.0;
        for (int i = -3; i <= 3; i++) {
            float dark = 1.0 - luma(texture(uTile, vMap + vec2(0.0, float(i) * 0.0045)).rgb) / skinY;
            near += clamp(dark, 0.0, 1.0) * (4.0 - abs(float(i))) / 16.0;
        }
        float hair = smoothstep(0.10, 0.42, 1.0 - shade / skinY);
        float beside = smoothstep(0.05, 0.32, near);
        float grown = max(hair, 0.55 * beside);
        c = mix(c, min(c, uBrow.rgb * exposure * (0.55 + 0.9 * luma(c))), lipMap.a * uBrow.a * grown);
    }
    vec3 lid = uShadow.rgb / 0.86;
    c = mix(c, c * lid, eyeMap.r * uShadow.a);
    c += eyeMap.r * uEyeLook.x * uShadow.a * c * (1.0 - c) * 0.85 * smoothstep(0.75, 1.2, luma(soft) / uSkinTone.a);
    c = mix(c, c * uDeep.rgb * 1.15, eyeMap.g * uDeep.a);
    c += eyeMap.a * uEyeLook.y * c * (1.0 - c) * 0.75;
    c = mix(c, uLiner.rgb * exposure, eyeMap.b * uLiner.a * 0.92);
#endif
    return clamp(c, 0.0, 1.0);
}

void main() {
    highp float own = dot(vPlace, vPlace);
    highp vec2 d0 = (vPlace - uOther0.xy) * uOther0.z;
    highp vec2 d1 = (vPlace - uOther1.xy) * uOther1.z;
    if (own > min(dot(d0, d0), dot(d1, d1))) discard;
    oColor = vec4(graded(face(texture(uSource, vTex).rgb)), 1.0);
}
