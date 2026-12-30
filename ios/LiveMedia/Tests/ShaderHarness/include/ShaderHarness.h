#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// RGBA の Float を、上の行から詰めて並べた絵。1枚に1チャンネルや2チャンネルしか使わない絵も、同じ形で渡す。
typedef struct {
    const float *_Nonnull pixels;
    int32_t width;
    int32_t height;
} HarnessTexture;

typedef struct {
    bool isYuv;
    bool hasBeauty;
    bool hasColor;
    bool isRounded;
    bool hasInnerRing;
} HarnessFlags;

typedef enum { HarnessBeauty, HarnessVideo, HarnessPicture } HarnessKind;

// 四角1つを、`target`（RGBA・Float）に重ねる。`uniforms` は `DrawUniforms` の中身そのまま。
// 四角は、回転していないものだけを描ける。
void harness_draw(
    HarnessKind kind, HarnessFlags flags, const void *_Nonnull uniforms, const HarnessTexture *_Nonnull textures, int32_t count,
    float *_Nonnull target, int32_t width, int32_t height, bool blends);

int32_t harness_uniforms_size(void);

#ifdef __cplusplus
}
#endif
