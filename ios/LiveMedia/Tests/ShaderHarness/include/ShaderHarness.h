#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// RGBA の Float を、上の行から詰めて並べた絵。1枚に1チャンネルや2チャンネルしか使わない絵も、同じ形で渡す。
typedef struct {
    const float *_Nullable pixels;
    int32_t width;
    int32_t height;
} HarnessTexture;

// 描き先。形は `HarnessTexture` と同じ。
typedef struct {
    float *_Nonnull pixels;
    int32_t width;
    int32_t height;
} HarnessTarget;

typedef struct {
    bool isYuv;
    bool hasSkin;
    bool hasColor;
    bool isRounded;
    bool hasMakeup;
    bool hasFilter;
} HarnessFlags;

typedef enum {
    HarnessVideo, HarnessPicture, HarnessCopy, HarnessBlur, HarnessMap, HarnessInside, HarnessPatch, HarnessWear
} HarnessKind;

// 1回の描画に渡すもの。使わない所は 0 のままでよい。
typedef struct {
    HarnessKind kind;
    HarnessFlags flags;
    // `DrawUniforms`・`FaceUniforms` の中身そのまま。
    const void *_Nullable draw;
    const void *_Nullable face;
    // 番号は、シェーダーの `[[texture(n)]]` と同じ。2 は立体の表（幅が1辺、高さは 1辺 x 1辺）。
    HarnessTexture textures[9];
    // 三角形の網（HarnessMap から後ろ）。無ければ四角1つ。
    const void *_Nullable moving;
    const void *_Nullable fixed;
    const uint16_t *_Nullable indices;
    int32_t count;
    bool blends;
} HarnessCall;

// `targets` は1枚。HarnessMap と HarnessInside だけは4枚。
void harness_draw(const HarnessCall *_Nonnull call, const HarnessTarget *_Nonnull targets);

int32_t harness_draw_uniforms_size(void);
int32_t harness_face_uniforms_size(void);

// zlib で縮めたファイルの中身を戻す。戻した大きさが `size` と違えば false。
bool harness_inflate(const uint8_t *_Nonnull from, int32_t count, uint8_t *_Nonnull to, int32_t size);

#ifdef __cplusplus
}
#endif
