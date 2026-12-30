// どの絵にも使う計算と、Swift から受け取る数の並び。
#pragma once
#include <metal_stdlib>
using namespace metal;

// Swift の `DrawUniforms` と同じ並び。
struct DrawUniforms {
    float4 position[2];   // 四角の中の位置（顔のまわりなら、顔の中の長さ）→ 画面の位置。1行ずつ (x に掛ける数, y に掛ける数, 足す数)
    float4 uv[2];         // 同じ位置 → 絵の中の位置
    float4 color[3];      // 色の調整。R・G・B の順に1行ずつ
    float4 look;          // (中間の持ち上げ, フィルターの濃さ, 濃さ, 角の半径)
    float4 size;          // (幅, 高さ, -, -)。画素
    float4 yuvRange;      // (Y に掛ける数, Y から引く数, 色差に掛ける数, -)
    float4 yuvMatrix;     // (R の Cr, G の Cb, G の Cr, B の Cb)
    float4 step;          // 縮めて写すとき: 出力の1画素ぶんの動きを、絵の中の位置に直したもの (横.x, 横.y, 縦.x, 縦.y)。ぼかし: 1歩 (x, y)
};

// Swift の `FaceUniforms` と同じ並び。
struct FaceUniforms {
    float4 box;           // 顔のまわりの四角（左・上・幅・高さ。顔の幅が 1）
    float4 other[2];      // ほかの顔の中心（xy）と大きさの比（z）
    float4 skinTone;      // 肌の色の実測・その明るさ
    float4 care;          // なめらか・明るさ・血色・つや
    float4 lines;         // くま・ほうれい線・歯・目
    float4 form;          // 立体感・鼻筋の光・口より下かの境目・口が隠れていない割合
    float4 lip;           // 色・濃さ（下の6つも）
    float4 lipLook;       // 内側の濃さ・つや・いまの唇の明るさ・-
    float4 cheek;
    float4 brow;
    float4 shadow;
    float4 deep;
    float4 liner;
    float4 eyeLook;       // きらめき・涙袋・左右の目が隠れていない割合
    float4 light;         // 飾りに掛ける光の色・濃さ
    float4 amount;        // (効かせる割合, ぼかしで同じ肌とみなす狭さ, -, -)
};

// 要らない計算は、組み立てるときに丸ごと外す。番号は `MetalRenderer.swift` と同じ。
constant bool isYuv [[function_constant(0)]];
constant bool hasSkin [[function_constant(1)]];
constant bool hasColor [[function_constant(2)]];
constant bool isRounded [[function_constant(3)]];
constant bool hasMakeup [[function_constant(4)]];
constant bool hasFilter [[function_constant(5)]];
// 下ごしらえの絵が要るか（`hasSkin` か `hasMakeup`）。
constant bool isPrepared [[function_constant(6)]];

constexpr sampler smoothing(filter::linear, address::clamp_to_edge);

static constant float3 lumaWeights = float3(0.2126, 0.7152, 0.0722);

static inline float luma(float3 c) { return dot(c, lumaWeights); }

static inline float2 placed(constant float4 *rows, float2 p) {
    return float2(dot(rows[0].xyz, float3(p, 1.0)), dot(rows[1].xyz, float3(p, 1.0)));
}

// 映像の1点。カメラと復号器は明るさと色差の2枚、それ以外は1枚。
static inline float3 videoColor(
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

// 画面全体の色。映像の1枚と、顔のまわりと、飾りで同じ計算を使う。
static inline float3 graded(float3 c, constant DrawUniforms &draw, texture3d<float> cube) {
    if (hasColor) {
        float4 one = float4(c, 1.0);
        c = clamp(float3(dot(draw.color[0], one), dot(draw.color[1], one), dot(draw.color[2], one)), 0.0, 1.0);
        // 白と黒を動かさずに中間だけを持ち上げる。白飛びを増やさない。
        c += draw.look.x * c * (1.0 - c);
    }
    if (hasFilter) {
        c = mix(c, cube.sample(smoothing, c * (32.0 / 33.0) + 0.5 / 33.0).rgb, draw.look.y);
    }
    return c;
}
