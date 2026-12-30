// 合成の計算。Android の beauty.frag・camera.frag・picture.frag と同じ式で、同じ見た目にする。
// 要らない計算は、組み立てるときに丸ごと外す（function_constant）。
// Linux の試験（Tests/ShaderHarness）が、このファイルをそのまま CPU で動かして数を確かめる。
#include <metal_stdlib>
using namespace metal;

// Swift の `DrawUniforms` と同じ並び。
struct DrawUniforms {
    float4 position[2];   // 四角の中の位置 → 画面の位置。1行ずつ (x に掛ける数, y に掛ける数, 足す数)
    float4 uv[2];         // 四角の中の位置 → 絵の中の位置
    float4 color[3];      // 色の調整。R・G・B の順に1行ずつ
    float4 look;          // (中間の持ち上げ, 美肌の強さ, 濃さ, 角の半径)
    float4 size;          // (幅, 高さ, -, -)。画素
    float4 yuvRange;      // (Y に掛ける数, Y から引く数, 色差に掛ける数, -)
    float4 yuvMatrix;     // (R の Cr, G の Cb, G の Cr, B の Cb)
    float4 step;          // 美肌: 出力の1画素ぶんの動きを、絵の中の位置に直したもの (横.x, 横.y, 縦.x, 縦.y)
};

constant bool isYuv [[function_constant(0)]];
constant bool hasBeauty [[function_constant(1)]];
constant bool hasColor [[function_constant(2)]];
constant bool isRounded [[function_constant(3)]];
constant bool hasInnerRing [[function_constant(4)]];

struct Corner {
    float4 position [[position]];
    float2 uv;
    float2 layer;
};

constexpr sampler smoothing(filter::linear, address::clamp_to_edge);

// 頂点の配列を持たず、番号だけから四角を作る。
vertex Corner quadVertex(uint index [[vertex_id]], constant DrawUniforms &draw [[buffer(0)]]) {
    float3 p = float3(float(index & 1), float(index >> 1), 1.0);
    Corner out;
    out.position = float4(dot(draw.position[0].xyz, p), dot(draw.position[1].xyz, p), 0.0, 1.0);
    out.uv = float2(dot(draw.uv[0].xyz, p), dot(draw.uv[1].xyz, p));
    out.layer = p.xy;
    return out;
}

// 映像の1点。カメラと復号器は明るさと色差の2枚、それ以外は1枚。
static float3 videoColor(
    texture2d<float> first, texture2d<float> chroma, float2 uv, constant DrawUniforms &draw
) {
    if (!isYuv) { return first.sample(smoothing, uv).rgb; }
    float y = (first.sample(smoothing, uv).r - draw.yuvRange.y) * draw.yuvRange.x;
    float2 c = (chroma.sample(smoothing, uv).rg - 0.5) * draw.yuvRange.z;
    float3 rgb = float3(
        y + draw.yuvMatrix.x * c.y, y + draw.yuvMatrix.y * c.x + draw.yuvMatrix.z * c.y, y + draw.yuvMatrix.w * c.x
    );
    return clamp(rgb, 0.0, 1.0);
}

constant float3 lumaWeights = float3(0.2126, 0.7152, 0.0722);

// 2重の輪（内側は半径2.2、外側は5）。軽い方では外側だけを使う。
constant float2 ring[8] = {
    float2(1.0, 0.0), float2(0.7071, 0.7071), float2(0.0, 1.0), float2(-0.7071, 0.7071),
    float2(-1.0, 0.0), float2(-0.7071, -0.7071), float2(0.0, -1.0), float2(0.7071, -0.7071)
};

// 肌らしさ。明るさを見ず色味だけで決めるので、明るい肌にも濃い肌にも効く。
static float skin(float3 c) {
    float cb = dot(c, float3(-0.1146, -0.3854, 0.5)) + 0.5;
    float cr = dot(c, float3(0.5, -0.4542, -0.0458)) + 0.5;
    float2 d = (float2(cb, cr) - float2(0.42, 0.585)) / 0.09;
    return exp(-dot(d, d));
}

// 美肌の下ごしらえ。縮めた解像度で1回だけ通し、境界を残すぼかしを rgb に、肌らしさを a に書く。
// 顔の検出に頼らない。肌らしさも境界の重みも、しきい値で切らず連続の重みにする（切ると境目が見え、ちらつく）。
fragment float4 beautyFragment(
    Corner in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]],
    texture2d<float> first [[texture(0)]], texture2d<float> chroma [[texture(1)]]
) {
    float3 center = videoColor(first, chroma, in.uv, draw);
    float luma = dot(center, lumaWeights);
    float3 sum = center;
    float weight = 1.0;
    for (int i = 0; i < 8; i++) {
        for (int inner = 0; inner < (hasInnerRing ? 2 : 1); inner++) {
            float2 offset = ring[i] * (inner == 0 ? 5.0 : 2.2);
            float3 c = videoColor(first, chroma, in.uv + offset.x * draw.step.xy + offset.y * draw.step.zw, draw);
            float d = (dot(c, lumaWeights) - luma) * 9.0;
            float w = (inner == 0 ? 0.6 : 0.9) * exp(-d * d);
            sum += c * w;
            weight += w;
        }
    }
    float3 smoothed = sum / weight;
    return float4(smoothed, skin(smoothed));
}

// 映像の1枚。
fragment float4 videoFragment(
    Corner in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]],
    texture2d<float> first [[texture(0)]], texture2d<float> chroma [[texture(1)]],
    texture2d<float> smooth [[texture(2)]]
) {
    float3 c = videoColor(first, chroma, in.uv, draw);
    if (hasBeauty) {
        float4 s = smooth.sample(smoothing, in.layer);
        float d = dot(c - s.rgb, lumaWeights) * 6.0;
        // 目・眉・髪のように元とぼかしが大きく違うところは、元のまま残す。
        c = mix(c, s.rgb, draw.look.y * s.a * exp(-d * d));
    }
    if (hasColor) {
        float4 one = float4(c, 1.0);
        c = clamp(float3(dot(draw.color[0], one), dot(draw.color[1], one), dot(draw.color[2], one)), 0.0, 1.0);
        // 白と黒を動かさずに中間だけを持ち上げる。白飛びを増やさない。
        c += draw.look.x * c * (1.0 - c);
    }
    float a = draw.look.z;
    if (isRounded) {
        float2 q = abs(in.layer - 0.5) * draw.size.xy - (draw.size.xy * 0.5 - draw.look.w);
        float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - draw.look.w;
        a *= clamp(0.5 - outside, 0.0, 1.0);
    }
    return float4(c * a, a);
}

// 画像・文字・画面の側が描いた絵。元は透明度を掛け終えた色。
fragment float4 pictureFragment(
    Corner in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]], texture2d<float> first [[texture(0)]]
) {
    return first.sample(smoothing, in.uv) * draw.look.z;
}
