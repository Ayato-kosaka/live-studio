#include "ShaderHarness.h"

#pragma clang diagnostic ignored "-Wunknown-attributes"
#pragma clang diagnostic ignored "-Wignored-attributes"
#include "../../Sources/LiveMedia/Shaders/Compose.metal"

int32_t harness_uniforms_size(void) { return sizeof(DrawUniforms); }

void harness_draw(
    HarnessKind kind, HarnessFlags flags, const void *uniforms, const HarnessTexture *textures, int32_t count,
    float *target, int32_t width, int32_t height, bool blends) {
    isYuv = flags.isYuv;
    hasBeauty = flags.hasBeauty;
    hasColor = flags.hasColor;
    isRounded = flags.isRounded;
    hasInnerRing = flags.hasInnerRing;
    DrawUniforms draw = *static_cast<const DrawUniforms *>(uniforms);
    texture2d<float> bound[3];
    for (int i = 0; i < count && i < 3; i++) {
        bound[i].pixels = textures[i].pixels;
        bound[i].width = textures[i].width;
        bound[i].height = textures[i].height;
    }
    Corner topLeft = quadVertex(0, draw), topRight = quadVertex(1, draw), bottomLeft = quadVertex(2, draw);
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            // 画素の中心が四角のどこか。
            float px = (x + 0.5f) / width * 2 - 1, py = 1 - (y + 0.5f) / height * 2;
            float u = (px - topLeft.position.x) / (topRight.position.x - topLeft.position.x);
            float v = (py - topLeft.position.y) / (bottomLeft.position.y - topLeft.position.y);
            if (u < 0 || u >= 1 || v < 0 || v >= 1) { continue; }
            Corner in;
            in.layer = float2(u, v);
            in.uv = topLeft.uv + (topRight.uv - topLeft.uv) * u + (bottomLeft.uv - topLeft.uv) * v;
            float4 out = kind == HarnessBeauty ? beautyFragment(in, draw, bound[0], bound[1])
                : kind == HarnessVideo         ? videoFragment(in, draw, bound[0], bound[1], bound[2])
                                               : pictureFragment(in, draw, bound[0]);
            float *p = target + 4 * (y * width + x);
            float keep = blends ? 1 - out.a : 0;
            const float values[4] = {out.r, out.g, out.b, out.a};
            for (int i = 0; i < 4; i++) { p[i] = values[i] + p[i] * keep; }
        }
    }
}
