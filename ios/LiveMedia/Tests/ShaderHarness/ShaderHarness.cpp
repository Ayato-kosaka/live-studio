#include "ShaderHarness.h"

#include <zlib.h>

#pragma clang diagnostic ignored "-Wunknown-attributes"
#pragma clang diagnostic ignored "-Wignored-attributes"
#include "../../Sources/LiveMedia/Shaders/Compose.metal"
#include "../../Sources/LiveMedia/Shaders/Face.metal"

int32_t harness_draw_uniforms_size(void) { return sizeof(DrawUniforms); }
int32_t harness_face_uniforms_size(void) { return sizeof(FaceUniforms); }

namespace {
/// 三角形1つを塗る。`Point` は、位置から始まる Float だけの並び。画素の中心が中にある画素だけを、1度ずつ描く。
template <typename Point, typename Shade>
void triangle(const Point &a, const Point &b, const Point &c, int width, int height, Shade shade) {
    auto place = [&](const Point &p) { return float2((p.position.x + 1) / 2 * width, (1 - p.position.y) / 2 * height); };
    float2 p[3] = {place(a), place(b), place(c)};
    float area = (p[1].x - p[0].x) * (p[2].y - p[0].y) - (p[1].y - p[0].y) * (p[2].x - p[0].x);
    if (area == 0) { return; }
    // 下向きの座標で負なら、見た目は反時計回り（表）。
    bool isFront = area < 0;
    float x0 = std::min({p[0].x, p[1].x, p[2].x}), x1 = std::max({p[0].x, p[1].x, p[2].x});
    float y0 = std::min({p[0].y, p[1].y, p[2].y}), y1 = std::max({p[0].y, p[1].y, p[2].y});
    const float *values[3] = {&a.position.x, &b.position.x, &c.position.x};
    for (int y = std::max(0, int(y0)); y < std::min(height, int(y1) + 1); y++) {
        for (int x = std::max(0, int(x0)); x < std::min(width, int(x1) + 1); x++) {
            float share[3];
            bool inside = true;
            for (int i = 0; i < 3 && inside; i++) {
                const float2 &from = p[(i + 1) % 3], &to = p[(i + 2) % 3];
                float side = ((to.x - from.x) * (y + 0.5f - from.y) - (to.y - from.y) * (x + 0.5f - from.x)) / area;
                // 隣の三角形と分け合う辺の上の画素は、片方だけが描く。
                float dx = (to.x - from.x) * (isFront ? -1 : 1), dy = (to.y - from.y) * (isFront ? -1 : 1);
                inside = side > 0 || (side == 0 && (dy < 0 || (dy == 0 && dx > 0)));
                share[i] = side;
            }
            if (!inside) { continue; }
            Point in;
            float *out = &in.position.x;
            for (size_t i = 0; i < sizeof(Point) / sizeof(float); i++) {
                out[i] = values[0][i] * share[0] + values[1][i] * share[1] + values[2][i] * share[2];
            }
            discarded = false;
            shade(in, isFront, x, y);
        }
    }
}

void write(const HarnessTarget &target, int x, int y, float4 color, bool blends) {
    if (discarded) { return; }
    float *p = target.pixels + 4 * (y * target.width + x);
    float keep = blends ? 1 - color.a : 0;
    const float values[4] = {color.r, color.g, color.b, color.a};
    for (int i = 0; i < 4; i++) { p[i] = values[i] + p[i] * keep; }
}
}  // namespace

void harness_draw(const HarnessCall *call, const HarnessTarget *targets) {
    HarnessFlags flags = call->flags;
    isYuv = flags.isYuv;
    hasSkin = flags.hasSkin;
    hasColor = flags.hasColor;
    isRounded = flags.isRounded;
    hasMakeup = flags.hasMakeup;
    hasFilter = flags.hasFilter;
    isPrepared = hasSkin || hasMakeup;
    static DrawUniforms noDraw;
    static FaceUniforms noFace;
    DrawUniforms draw = call->draw ? *static_cast<const DrawUniforms *>(call->draw) : noDraw;
    FaceUniforms face = call->face ? *static_cast<const FaceUniforms *>(call->face) : noFace;
    texture2d<float> t[9];
    for (int i = 0; i < 9; i++) { t[i] = {call->textures[i].pixels, call->textures[i].width, call->textures[i].height}; }
    texture3d<float> cube = {call->textures[2].pixels, call->textures[2].width};
    const HarnessTarget &target = targets[0];

    auto strip = [&](auto corner, auto shade) {
        auto a = corner(0), b = corner(1), c = corner(2), d = corner(3);
        triangle(a, b, c, target.width, target.height, shade);
        triangle(c, b, d, target.width, target.height, shade);
    };
    auto mesh = [&](auto corner, auto shade) {
        for (int i = 0; i < call->count; i += 3) {
            triangle(corner(call->indices[i]), corner(call->indices[i + 1]), corner(call->indices[i + 2]), target.width, target.height, shade);
        }
    };
    auto quad = [&](auto color) {
        strip([&](uint i) { return quadVertex(i, draw); }, [&](Corner in, bool, int x, int y) { write(target, x, y, color(in), call->blends); });
    };
    auto maps = [&](auto color) {
        mesh([&](uint i) { return faceMapVertex(i, face, static_cast<const float4 *>(call->moving), static_cast<const float2 *>(call->fixed)); },
             [&](MapPoint in, bool isFront, int x, int y) {
                 FaceMaps out = color(in, isFront);
                 const float4 all[4] = {out.skin, out.light, out.lip, out.eye};
                 for (int i = 0; i < 4; i++) { write(targets[i], x, y, all[i], false); }
             });
    };
    switch (call->kind) {
        case HarnessVideo: return quad([&](Corner in) { return videoFragment(in, draw, t[0], t[1], cube); });
        case HarnessPicture: return quad([&](Corner in) { return pictureFragment(in, draw, t[0]); });
        case HarnessCopy: return quad([&](Corner in) { return copyFragment(in, draw, t[0], t[1]); });
        case HarnessBlur:
            return strip([&](uint i) { return faceBlurVertex(i); },
                         [&](BlurPoint in, bool, int x, int y) { write(target, x, y, faceBlurFragment(in, draw, face, t[0], t[1]), false); });
        case HarnessMap: return maps([&](MapPoint in, bool isFront) { return faceMapFragment(in, isFront, t[0], t[1], t[2], t[3]); });
        case HarnessInside: return maps([&](MapPoint in, bool) { return faceInsideFragment(in); });
        case HarnessPatch:
            return mesh(
                [&](uint i) { return facePatchVertex(i, draw, face, static_cast<const float2 *>(call->moving), static_cast<const float2 *>(call->fixed)); },
                [&](PatchPoint in, bool, int x, int y) {
                    write(target, x, y, facePatchFragment(in, draw, face, t[0], t[1], cube, t[3], t[4], t[5], t[6], t[7], t[8]), false);
                });
        case HarnessWear:
            return mesh(
                [&](uint i) { return faceWearVertex(i, draw, static_cast<const float4 *>(call->moving), static_cast<const float2 *>(call->fixed)); },
                [&](WearPoint in, bool, int x, int y) { write(target, x, y, faceWearFragment(in, draw, face, t[0], cube), true); });
    }
}

bool harness_inflate(const uint8_t *from, int32_t count, uint8_t *to, int32_t size) {
    uLongf done = size;
    return uncompress(to, &done, from, count) == Z_OK && done == uLongf(size);
}
