// 合成の計算。Android の camera.frag・picture.frag と同じ式で、同じ見た目にする。
// Linux の試験（Tests/ShaderHarness）が、このファイルと Face.metal をそのまま CPU で動かして数を確かめる。
#include "Look.h"

struct Corner {
    float4 position [[position]];
    float2 uv;
    float2 layer;
};

// 頂点の配列を持たず、番号だけから四角を作る。
vertex Corner quadVertex(uint index [[vertex_id]], constant DrawUniforms &draw [[buffer(0)]]) {
    float2 p = float2(float(index & 1), float(index >> 1));
    Corner out;
    out.position = float4(placed(draw.position, p), 0.0, 1.0);
    out.uv = placed(draw.uv, p);
    out.layer = p;
    return out;
}

// カメラ・外の映像・動画。透明度を持たず、色の調整と角丸が効く。
fragment float4 videoFragment(
    Corner in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]],
    texture2d<float> first [[texture(0)]], texture2d<float> chroma [[texture(1), function_constant(isYuv)]],
    texture3d<float> cube [[texture(2), function_constant(hasFilter)]]
) {
    float3 c = graded(videoColor(first, chroma, in.uv, draw), draw, cube);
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

// 顔のまわりを、傾きを戻して小さく写す。点を探す用の絵と、肌の下ごしらえの両方に使う。
fragment float4 copyFragment(
    Corner in [[stage_in]], constant DrawUniforms &draw [[buffer(0)]],
    texture2d<float> first [[texture(0)]], texture2d<float> chroma [[texture(1), function_constant(isYuv)]]
) {
    // 縮めるときに画素を飛ばさないよう、出力の1画素の中を4か所読む。
    float2 a = 0.25 * (draw.step.xy + draw.step.zw);
    float2 b = 0.25 * (draw.step.xy - draw.step.zw);
    float3 c = videoColor(first, chroma, in.uv + a, draw) + videoColor(first, chroma, in.uv + b, draw)
        + videoColor(first, chroma, in.uv - b, draw) + videoColor(first, chroma, in.uv - a, draw);
    return float4(c * 0.25, 1.0);
}
