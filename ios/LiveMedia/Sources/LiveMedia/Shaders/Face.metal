// 顔の補正の計算。Android の face_*.vert・face_*.frag と同じ式で、同じ見た目にする。値の意味は docs/beauty.md。
// 絵の上下が Android と逆（こちらは左上が原点）なので、縦のずらしの向きだけが違う。
#include "Look.h"

constexpr sampler mipped(filter::linear, mip_filter::linear, address::clamp_to_edge);

struct BlurPoint {
    float4 position [[position]];
    float2 uv;
};

vertex BlurPoint faceBlurVertex(uint index [[vertex_id]]) {
    float2 p = float2(float(index & 1), float(index >> 1));
    BlurPoint out;
    out.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    out.uv = p;
    return out;
}

// 肌のむらを取り出すための、広いぼかし。肌の上だけを平均し、髪・目・唇・背景の色を混ぜない。縦と横の2回に分ける。
fragment float4 faceBlurFragment(
    BlurPoint in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]], constant FaceUniforms &face [[buffer(1)]],
    texture2d<float> source [[texture(0)]], texture2d<float> mask [[texture(1)]]
) {
    float3 center = source.sample(smoothing, in.uv).rgb;
    float y = luma(center);
    float3 sum = center * 0.02;
    float weight = 0.02;
    for (int i = -6; i <= 6; i++) {
        float2 at = in.uv + float(i) * draw.step.xy;
        float3 c = source.sample(smoothing, at).rgb;
        // 明るさの差をどこまで同じ肌とみなすか。暗い絵では狭くする。
        float d = (luma(c) - y) * face.amount.y;
        float s = float(i) / 3.4;
        float w = mask.sample(smoothing, at).r * exp(-0.5 * s * s - d * d);
        sum += c * w;
        weight += w;
    }
    return float4(sum / weight, 1.0);
}

struct MapPoint {
    float4 position [[position]];
    float2 uv;
    float facing;
};

// 顔の網を、顔のまわりの四角いっぱいに描く。`moving` の z は、こちらを向いている割合。
vertex MapPoint faceMapVertex(
    uint index [[vertex_id]], constant FaceUniforms &face [[buffer(1)]], const device float4 *moving [[buffer(2)]],
    const device float2 *fixed [[buffer(3)]]
) {
    float2 p = (moving[index].xy - face.box.xy) / face.box.zw;
    MapPoint out;
    out.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    out.uv = fixed[index];
    out.facing = moving[index].z;
    return out;
}

struct FaceMaps {
    float4 skin [[color(0)]];
    float4 light [[color(1)]];
    float4 lip [[color(2)]];
    float4 eye [[color(3)]];
};

// どこに何を効かせるかを、いまの顔の形に合わせて描く。横顔の向こう側へ回り込む所は、だんだん弱める。
fragment FaceMaps faceMapFragment(
    MapPoint in [[stage_in]], bool isFront [[front_facing]],
    texture2d<float> region0 [[texture(0)]], texture2d<float> region1 [[texture(1)]],
    texture2d<float> region2 [[texture(2)]], texture2d<float> region3 [[texture(3)]]
) {
    FaceMaps out;
    out.skin = region0.sample(mipped, in.uv) * in.facing;
    out.light = float4(region1.sample(mipped, in.uv).rgb * in.facing, 0.0);
    out.lip = region2.sample(mipped, in.uv) * in.facing;
    out.eye = region3.sample(mipped, in.uv) * in.facing;
    if (!isFront) { discard_fragment(); }
    return out;
}

// 目と口の内側。
fragment FaceMaps faceInsideFragment(MapPoint in [[stage_in]]) {
    FaceMaps out;
    out.skin = float4(0.0, 0.0, 0.0, 0.0);
    out.light = float4(0.0, 0.0, 0.0, 1.0);
    out.lip = out.skin;
    out.eye = out.skin;
    return out;
}

struct PatchPoint {
    float4 position [[position]];
    float2 uv;
    float2 from;
    float2 place;
    float2 map;
};

// 顔のまわりの格子。出す場所は動かさず、元の絵のどこを見るかをずらす。
vertex PatchPoint facePatchVertex(
    uint index [[vertex_id]], constant DrawUniforms &draw [[buffer(0)]], constant FaceUniforms &face [[buffer(1)]],
    const device float2 *moving [[buffer(2)]], const device float2 *fixed [[buffer(3)]]
) {
    PatchPoint out;
    out.place = fixed[index];
    out.from = fixed[index] + moving[index];
    out.uv = placed(draw.uv, out.from);
    out.map = (out.from - face.box.xy) / face.box.zw;
    out.position = float4(placed(draw.position, out.place), 0.0, 1.0);
    return out;
}

// 首や耳の肌。顔だけ明るくなって首と色が分かれないよう、色みが顔の肌に近い所へ、輪郭の外でも弱く効かせる。
static inline float bodySkin(float3 c, float2 place, constant FaceUniforms &face) {
    float3 a = c / max(0.05, c.r + c.g + c.b);
    float3 b = face.skinTone.rgb / max(0.05, face.skinTone.r + face.skinTone.g + face.skinTone.b);
    float2 d = (a.rg - b.rg) / 0.045;
    float near = exp(-dot(d, d)) * smoothstep(0.25, 0.55, luma(c) / face.skinTone.a);
    float2 p = abs(place - float2(0.0, 0.35)) / float2(0.75, 1.0);
    return near * (1.0 - smoothstep(0.55, 1.0, max(p.x, p.y)));
}

// 粗いぼかしを、髪と肌の境目で階段にせずに読む。まわりの4つのうち、その画素と明るさの近い側だけを使う。
static inline float3 softAt(texture2d<float> soft, float2 map, float3 like, constant FaceUniforms &face) {
    float3 sum = float3(0.0, 0.0, 0.0);
    float weight = 0.0;
    float y = luma(like);
    float reach = 5.0 / max(0.12, face.skinTone.a);
    for (int i = 0; i < 4; i++) {
        float2 to = float2(i < 2 ? -1.0 : 1.0, (i == 0 || i == 2) ? -1.0 : 1.0) * 0.0045;
        float3 s = soft.sample(smoothing, map + to).rgb;
        float d = (luma(s) - y) * reach;
        float w = exp(-d * d) + 0.002;
        sum += s * w;
        weight += w;
    }
    return sum / weight;
}

// 下ごしらえの絵。
struct Prepared {
    texture2d<float> tile, soft, skin, light, lip, eye;
};

// 肌と顔の光。
static inline float3 cared(float3 c, PatchPoint in, float inBox, float3 tile, float3 soft, thread const Prepared &maps, constant FaceUniforms &face) {
    float tone = face.skinTone.a;
    float light = tone / 0.72;
    float mouthTop = face.form.z;
    // 手やマイクが口の前にあるときは、口から下に何もしない。
    float shown = mix(1.0, face.form.w, smoothstep(mouthTop - 0.06, mouthTop + 0.02, in.from.y));
    float4 skinMap = maps.skin.sample(smoothing, in.map) * (inBox * shown);
    // 前髪やひげ・めがねの上では弱める。肌の実測と、明るさか色みが大きく違う所。
    float3 q = soft / max(luma(soft), 0.03) - face.skinTone.rgb / tone;
    float like = exp(-dot(q, q) * 5.0) * smoothstep(0.18, 0.45, luma(soft) / tone);
    float skin = skinMap.r * like;

    // むらと質感を太さで分ける。写し（tile）を狭くならした mid より太いものがむら・にきび跡、細いものが毛穴と小じわ。
    float3 band = tile - soft;
    float3 fine = c - tile;
    float3 mid = tile;
    float rough = abs(luma(band));
    for (int i = 0; i < 4; i++) {
        float2 to = float2(i < 2 ? -0.006 : 0.006, (i == 0 || i == 2) ? -0.006 : 0.006);
        float3 t = maps.tile.sample(smoothing, in.map + to).rgb;
        mid += t;
        rough += abs(luma(t - soft));
    }
    mid = mid / 5.0;
    // 口のまわりのひげと剃り跡。細かい明暗が多いか、肌より暗く沈んだ所。ならすと毛が溶けて、あざのように見える。
    float sunk = max(0.0, 0.88 - luma(soft) / tone);
    float beard = smoothstep(0.035, 0.085, rough / (5.0 * tone) + 0.16 * sunk) * smoothstep(mouthTop - 0.08, mouthTop, in.from.y);
    // 生え際・めがねの縁のような強い境目は、肌のむらではないので触らない。
    float edges = smoothstep(0.10, 0.22, abs(luma(fine)) / tone) + smoothstep(0.16, 0.34, abs(luma(band)) / tone);
    float k = face.care.x * skin * (1.0 - min(edges, 1.0)) * (1.0 - 0.85 * beard);
    c = c - ((mid - soft) * (k * 0.96) + (tile - mid) * (k * 0.62) + fine * (k * (0.08 + 0.17 * face.care.x)));

    // くま・ほうれい線。まわりの肌より暗いぶんだけ持ち上げる。明るければ何もしない。
    // 見比べる先も肌の上だけにする。輪郭のそばで、うしろの明るい背景を拾わないように。
    float2 below = in.map + float2(0.0, 0.085);
    float3 cheek = maps.soft.sample(smoothing, below).rgb;
    c += clamp(cheek * 0.985 - soft, 0.0, 0.16) * (skinMap.g * maps.skin.sample(smoothing, below).r * face.lines.x * 0.9);
    float2 aside = float2(0.055, -0.03);
    float w0 = maps.skin.sample(smoothing, in.map + aside).r;
    float w1 = maps.skin.sample(smoothing, in.map - aside).r;
    float3 around = (maps.soft.sample(smoothing, in.map + aside).rgb * w0 + maps.soft.sample(smoothing, in.map - aside).rgb * w1)
        / max(w0 + w1, 0.01);
    c += clamp(around - soft, 0.0, 0.16) * (skinMap.b * min(w0 + w1, 1.0) * face.lines.y * 0.95 * (1.0 - beard));

    // 顔と、つながって見える首・耳へ。
    float body = max(skin, 0.85 * bodySkin(c, in.place, face) * face.amount.x);
    // 色ごとに持ち上げると、濃い肌では赤みが抜けて灰色に寄る。暗い所ほど、色の比を保って持ち上げる。
    float depth = luma(c);
    float3 room = 1.0 - mix(float3(depth, depth, depth), c, smoothstep(0.35, 0.75, depth));
    float3 lifted = c + (face.care.y * (face.care.y > 0.0 ? 0.62 : 0.55)) * c * room;
    float3 rosy = face.care.z > 0.0
        ? 1.0 + face.care.z * float3(0.045, -0.040, 0.012)
        : 1.0 - face.care.z * float3(-0.01, -0.085, -0.17);
    c = mix(c, lifted * rosy, body);

    // 立体感。影は肌の色を深くし、光は明るくする。
    float4 form = maps.light.sample(smoothing, in.map) * (inBox * shown);
    float3 white3 = float3(1.0, 1.0, 1.0);
    c = c * mix(white3, float3(0.80, 0.70, 0.66), form.r * face.form.x * 0.75 * like);
    c = c * mix(white3, float3(0.90, 0.85, 0.83), form.b * max(face.form.x * 0.8, face.form.y));
    c += (1.0 - c) * c * (form.g * max(face.form.x, face.form.y) * 0.40);

    // つや。もともと光の当たっている所を中心に、白でなく肌の明るい色を足す。
    float lit = smoothstep(0.80, 1.25, luma(soft) / tone);
    c = 1.0 - (1.0 - c) * (1.0 - (skinMap.a * face.care.w * (0.25 + 0.75 * lit) * light) * float3(0.30, 0.27, 0.25));

    // 白目と歯。色が薄くて明るい所だけ。
    float y = luma(c);
    float gray = 1.0 - smoothstep(0.10, 0.34, (max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b))) / max(y, 0.05));
    float mouth = step(mouthTop, in.from.y);
    float white = form.a * gray * smoothstep(0.42, 0.75, y / tone);
    float amount = white * mix(face.lines.w * 0.8, face.lines.z, mouth);
    c = mix(c, y * float3(1.0, 0.995, 0.985), amount * 0.65);
    c += (amount * 0.42) * c * (1.0 - c);
    // 瞳は明暗の差を広げる。
    float iris = form.a * (1.0 - mouth) * face.lines.w * (1.0 - white);
    return clamp(c + (c - tile) * (0.7 * iris) + (tile - soft * 0.35) * (0.10 * iris), 0.0, 1.0);
}

static inline float3 madeUp(float3 c, PatchPoint in, float inBox, float3 soft, thread const Prepared &maps, constant FaceUniforms &face) {
    float tone = face.skinTone.a;
    // 暗い肌と暗い照明は見分けられないので、色を沈めすぎない。
    float exposure = pow(tone / 0.72, 0.6);
    float4 lipMap = maps.lip.sample(smoothing, in.map) * inBox;
    float seen = mix(face.eyeLook.z, face.eyeLook.w, smoothstep(-0.06, 0.06, in.from.x));
    float4 eyeMap = maps.eye.sample(smoothing, in.map) * (inBox * seen);
    lipMap.a *= seen;
    float shade = luma(c);

    // 頬。肌の明暗を残して色みだけを寄せる。
    float3 q = soft / max(luma(soft), 0.03) - face.skinTone.rgb / tone;
    lipMap.b *= exp(-dot(q, q) * 5.0) * smoothstep(0.18, 0.45, luma(soft) / tone);
    float3 blush = face.cheek.rgb / max(luma(face.cheek.rgb), 0.05);
    c = mix(c, (shade * 0.985) * blush + 0.015, lipMap.b * face.cheek.a * 0.50);

    // 唇。もとの明暗を目当ての色に移す。
    float inner = mix(1.0, 0.35 + 0.65 * lipMap.g / max(lipMap.r, 0.05), face.lipLook.x);
    float relief = clamp(luma(c) / face.lipLook.z, 0.0, 2.2);
    float3 lip = face.lip.rgb * (exposure * mix(1.0, relief, 0.85));
    lip += (face.lipLook.y * exposure * smoothstep(1.08, 1.75, relief)) * float3(0.55, 0.50, 0.50);
    c = mix(c, lip, lipMap.r * face.lip.a * clamp(inner, 0.0, 1.0));

    // まゆ・まぶた・目のきわ。肌に色を重ねて沈める。
    // まゆは、いま生えている所に沿わせる。点から決めた形だけで塗ると、まゆの細い人・剃った人で二重になる。
    if (lipMap.a * face.brow.a > 0.002) {
        float skinY = max(luma(soft), 0.05);
        float near = 0.0;
        for (int i = -3; i <= 3; i++) {
            float dark = 1.0 - luma(maps.tile.sample(smoothing, in.map + float2(0.0, float(i) * 0.0045)).rgb) / skinY;
            near += clamp(dark, 0.0, 1.0) * (4.0 - abs(float(i))) / 16.0;
        }
        float hair = smoothstep(0.10, 0.42, 1.0 - shade / skinY);
        float beside = smoothstep(0.05, 0.32, near);
        float grown = max(hair, 0.55 * beside);
        c = mix(c, min(c, face.brow.rgb * (exposure * (0.55 + 0.9 * luma(c)))), lipMap.a * face.brow.a * grown);
    }
    c = mix(c, c * (face.shadow.rgb / 0.86), eyeMap.r * face.shadow.a);
    c += (eyeMap.r * face.eyeLook.x * face.shadow.a * 0.85 * smoothstep(0.75, 1.2, luma(soft) / tone)) * c * (1.0 - c);
    c = mix(c, c * face.deep.rgb * 1.15, eyeMap.g * face.deep.a);
    c += (eyeMap.a * face.eyeLook.y * 0.75) * c * (1.0 - c);
    return mix(c, face.liner.rgb * exposure, eyeMap.b * face.liner.a * 0.92);
}

// 顔のまわりの仕上げ。形・肌・メイク・色を、1回の描画でまとめて掛ける。
fragment float4 facePatchFragment(
    PatchPoint in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]], constant FaceUniforms &face [[buffer(1)]],
    texture2d<float> first [[texture(0)]], texture2d<float> chroma [[texture(1), function_constant(isYuv)]],
    texture3d<float> cube [[texture(2), function_constant(hasFilter)]],
    texture2d<float> tile [[texture(3), function_constant(isPrepared)]], texture2d<float> soft [[texture(4), function_constant(isPrepared)]],
    texture2d<float> skin [[texture(5), function_constant(isPrepared)]], texture2d<float> light [[texture(6), function_constant(isPrepared)]],
    texture2d<float> lip [[texture(7), function_constant(isPrepared)]], texture2d<float> eye [[texture(8), function_constant(isPrepared)]]
) {
    // 近い方の顔が、その画素を受け持つ。
    float own = dot(in.place, in.place);
    float2 d0 = (in.place - face.other[0].xy) * face.other[0].z;
    float2 d1 = (in.place - face.other[1].xy) * face.other[1].z;
    if (own > min(dot(d0, d0), dot(d1, d1))) {
        discard_fragment();
        return float4(0.0, 0.0, 0.0, 0.0);
    }
    float3 c = videoColor(first, chroma, in.uv, draw);
    if (isPrepared) {
        Prepared maps = {tile, soft, skin, light, lip, eye};
        float2 edge = min(in.map, 1.0 - in.map);
        float inBox = smoothstep(0.0, 0.03, min(edge.x, edge.y)) * face.amount.x;
        float3 sharp = tile.sample(smoothing, in.map).rgb;
        float3 wide = softAt(soft, in.map, sharp, face);
        if (hasSkin) { c = cared(c, in, inBox, sharp, wide, maps, face); }
        if (hasMakeup) { c = madeUp(c, in, inBox, wide, maps, face); }
    }
    return float4(graded(clamp(c, 0.0, 1.0), draw, cube), 1.0);
}

struct WearPoint {
    float4 position [[position]];
    float2 uv;
    float facing;
};

// 飾り。`moving` は顔の中の位置（xy）と、こちらを向いている割合（z）。
vertex WearPoint faceWearVertex(
    uint index [[vertex_id]], constant DrawUniforms &draw [[buffer(0)]], const device float4 *moving [[buffer(2)]],
    const device float2 *fixed [[buffer(3)]]
) {
    WearPoint out;
    out.position = float4(placed(draw.position, moving[index].xy), 0.0, 1.0);
    out.uv = fixed[index];
    out.facing = moving[index].z;
    return out;
}

// 飾りの絵に、その場の光の強さと色を掛ける。元は透明度を掛け終えた色。
fragment float4 faceWearFragment(
    WearPoint in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]], constant FaceUniforms &face [[buffer(1)]],
    texture2d<float> picture [[texture(0)]], texture3d<float> cube [[texture(2), function_constant(hasFilter)]]
) {
    float4 t = picture.sample(mipped, in.uv);
    float3 c = clamp(t.rgb / max(t.a, 0.0001) * face.light.rgb, 0.0, 1.0);
    float a = t.a * face.light.a * in.facing;
    return float4(graded(c, draw, cube) * a, a);
}
