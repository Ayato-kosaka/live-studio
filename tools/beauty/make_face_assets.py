#!/usr/bin/env python3
"""顔の点の網と、補正・メイクの「どこに効かせるか」の面を作る。

出力（Android はリソース、iPhone は同じファイルをそのまま使う）:
  mesh.bin   点468個の立体の位置（cm）と面の座標、三角形、目と口の内側の三角形
  region.bin 512x512・4色の面を4枚（zlib で圧縮）。塗る場所はどれもこのファイルで描いた自作の形
  *.png      人が確かめるための絵（--preview のとき）

入力の canonical_face_model.obj は MediaPipe（Apache-2.0）。
使い方: python3 make_face_assets.py canonical_face_model.obj 出力先 [--preview 確かめる絵の置き場]
"""
import struct
import sys
import zlib

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import gaussian_filter

SIZE = 512
SS = 4

OVAL = [10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150,
        136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109]
LIP_OUT = [61, 185, 40, 39, 37, 0, 267, 269, 270, 409, 291, 375, 321, 405, 314, 17, 84, 181, 91, 146]
LIP_IN = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95]
# 右目（絵の左側）。左目は左右を入れ替えて作る。
EYE_UP = [33, 246, 161, 160, 159, 158, 157, 173, 133]
EYE_LOW = [33, 7, 163, 144, 145, 153, 154, 155, 133]
LID1 = [130, 247, 30, 29, 27, 28, 56, 190, 243]
LID2 = [226, 113, 225, 224, 223, 222, 221, 189, 244]
LOW1 = [130, 25, 110, 24, 23, 22, 26, 112, 243]
LOW2 = [226, 31, 228, 229, 230, 231, 232, 233, 244]
LOW3 = [35, 111, 117, 118, 119, 120, 121, 128, 245]
# 網は生え際の手前で終わるので、額の上へ1段ひろげる。左のこめかみ側から順。
TOP_RING = [127, 162, 21, 54, 103, 67, 109, 10, 338, 297, 332, 284, 251, 389, 356]
BROW_UP = [70, 63, 105, 66, 107]
BROW_LOW = [46, 53, 52, 65, 55]


def load(path):
    v, t, f = [], [], []
    for line in open(path):
        p = line.split()
        if not p:
            continue
        if p[0] == "v":
            v.append([float(x) for x in p[1:4]])
        elif p[0] == "vt":
            t.append([float(x) for x in p[1:3]])
        elif p[0] == "f":
            f.append([[int(y) - 1 for y in x.split("/")] for x in p[1:4]])
    uv = np.zeros((len(v), 2))
    for tri in f:
        for vi, ti in tri:
            uv[vi] = t[ti]
    uv[:, 1] = 1 - uv[:, 1]  # 上を 0 にする
    return np.array(v), uv, np.array([[a[0] for a in tri] for tri in f])


class Painter:
    def __init__(self, uv):
        self.uv = uv

    def points(self, ids, mirror=False):
        p = np.array([self.uv[i] if isinstance(i, (int, np.integer)) else i for i in ids], float)
        if mirror:
            p = p * [-1, 1] + [1, 0]
        return p

    def polygon(self, pts, blur=0.0):
        im = Image.new("L", (SIZE * SS, SIZE * SS))
        ImageDraw.Draw(im).polygon([tuple(q * SIZE * SS) for q in pts], fill=255)
        return self._finish(im, blur)

    def stroke(self, pts, widths, blur):
        """太さの変わる線。細かく刻んで丸を並べる。"""
        im = Image.new("L", (SIZE * SS, SIZE * SS))
        d = ImageDraw.Draw(im)
        pts = np.array(pts, float)
        widths = np.interp(np.linspace(0, 1, len(pts)), np.linspace(0, 1, len(widths)), widths)
        seg = np.r_[0, np.cumsum(np.hypot(*np.diff(pts, axis=0).T))]
        for s in np.linspace(0, seg[-1], 400):
            c = np.array([np.interp(s, seg, pts[:, k]) for k in (0, 1)]) * SIZE * SS
            r = np.interp(s, seg, widths) * SIZE * SS / 2
            d.ellipse([c[0] - r, c[1] - r, c[0] + r, c[1] + r], fill=255)
        return self._finish(im, blur)

    def blob(self, center, rx, ry, angle=0.0, power=1.0):
        y, x = np.mgrid[0:SIZE, 0:SIZE] / SIZE + 0.5 / SIZE
        a = np.radians(angle)
        dx, dy = x - center[0], y - center[1]
        u = (dx * np.cos(a) + dy * np.sin(a)) / rx
        w = (-dx * np.sin(a) + dy * np.cos(a)) / ry
        return np.exp(-((u * u + w * w) ** power))

    @staticmethod
    def _finish(im, blur):
        a = np.asarray(im, float) / 255
        a = a.reshape(SIZE, SS, SIZE, SS).mean((1, 3))
        return gaussian_filter(a, blur * SIZE) if blur else a


def both(make):
    """右側の形を描き、左右を入れ替えたものと重ねる。"""
    a = make()
    return np.maximum(a, a[:, ::-1])


def smooth(pts, n=60):
    """点を通るなめらかな線（Catmull-Rom）。"""
    p = np.array(pts, float)
    p = np.vstack([2 * p[0] - p[1], p, 2 * p[-1] - p[-2]])
    out = []
    for i in range(1, len(p) - 2):
        for t in np.linspace(0, 1, n // (len(p) - 3) + 1, endpoint=False):
            a, b, c, d = p[i - 1:i + 3]
            out.append(0.5 * ((2 * b) + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - 3 * c + d - a) * t ** 3))
    out.append(p[-2])
    return np.array(out)


def ring(uv):
    """額の上へひろげた点の、面での位置と、ひろげる長さの割合（真ん中が 1、こめかみが 0）。"""
    n = len(TOP_RING)
    reach = np.sin(np.linspace(0, np.pi, n)) ** 0.8
    outward = uv[TOP_RING] - [0.5, 0.55]
    outward /= np.linalg.norm(outward, axis=1, keepdims=True)
    return np.clip(uv[TOP_RING] + outward * 0.10 * reach[:, None], 0.002, 0.998), reach


def paint(uv):
    P = Painter(uv)
    pt = lambda ids: P.points(ids)
    lerp = lambda a, b, t: pt(a) * (1 - t) + pt(b) * t
    yy, xx = np.mgrid[0:SIZE, 0:SIZE] / SIZE + 0.5 / SIZE
    side = np.abs(xx - 0.5)

    oval = P.polygon(pt(OVAL))
    lips = P.polygon(pt(LIP_OUT))
    slit = P.stroke(smooth(pt([78, 80, 82, 13, 312, 310, 308])), [0.004, 0.012, 0.012, 0.004], 0.003)
    eye = both(lambda: P.polygon(np.vstack([smooth(pt(EYE_UP)), smooth(pt(EYE_LOW))[::-1]])))
    brow_shape = both(lambda: P.polygon(np.vstack([smooth(pt(BROW_UP)), smooth(pt(BROW_LOW))[::-1]])))
    grow = lambda a, r, soft: np.clip(gaussian_filter(a, r * SIZE) * soft, 0, 1)

    # --- 面1: 肌・目の下・ほうれい線・つや
    top, reach = ring(uv)
    forehead = P.polygon(np.vstack([uv[TOP_RING], (uv[TOP_RING] + (top - uv[TOP_RING]) * 0.80)[::-1]]))
    skin = np.clip(gaussian_filter(np.maximum(oval, forehead), 0.018 * SIZE) * 2 - 1, 0, 1)
    nostril = both(lambda: P.blob(uv[[98, 97, 2, 60, 75]].mean(0), 0.028, 0.014))
    # まゆの毛は、シェーダーが強い境目として避ける。形で抜くと、まゆの細い人のまわりに肌の粗い所が残る
    keep_out = 1 - (1 - grow(eye, 0.008, 2.2)) * (1 - 0.15 * grow(brow_shape, 0.007, 1.9)) * (1 - grow(lips, 0.006, 1.7)) * (1 - 0.9 * nostril)
    skin = skin * (1 - keep_out)
    under = both(lambda: P.polygon(np.vstack([smooth(lerp(LOW1, LOW2, 0.1)[1:8]), smooth(lerp(LOW2, LOW3, 0.75)[1:8])[::-1]]), 0.012))
    under = np.clip(under * 1.25, 0, 1) * (0.6 + 0.4 * np.clip((0.40 - side * 1.0) * 4, 0, 1)) * (1 - grow(eye, 0.004, 1.5))
    fold = both(lambda: P.stroke(smooth(pt([129, 203, 206, 216, 212])), [0.022, 0.040, 0.044, 0.036, 0.020], 0.012))
    fold = np.clip(fold * 1.3, 0, 1) * (1 - grow(lips, 0.006, 1.6))
    gloss = np.maximum.reduce([
        0.95 * P.stroke(smooth(pt([168, 6, 197, 195, 5])), [0.010, 0.014, 0.014, 0.018], 0.010),
        0.9 * P.blob(uv[4], 0.024, 0.020),
        both(lambda: 0.95 * P.blob(uv[[117, 118, 50, 123]].mean(0) + [-0.004, -0.028], 0.085, 0.030, -24)),
        0.55 * P.blob(uv[[151, 9]].mean(0), 0.085, 0.060),
        0.5 * P.blob(uv[199], 0.035, 0.022),
        0.55 * P.blob(uv[[0, 164]].mean(0), 0.016, 0.010),
        both(lambda: 0.6 * P.blob(uv[243] + [0.004, 0.004], 0.014, 0.012)),
    ])
    gloss = gloss * (1 - grow(eye, 0.004, 1.5)) * (1 - grow(lips, 0.003, 1.4))
    a = np.stack([skin, under, fold, gloss], -1)

    # --- 面2: 影（頬の下・あご・こめかみ）・鼻筋の光・鼻のわきの影・（空き）
    hollow = both(lambda: P.stroke(smooth(pt([93, 177, 147, 187])), [0.090, 0.080, 0.060, 0.030], 0.028))
    line = np.clip(oval - gaussian_filter(oval, 0.045 * SIZE), 0, 1) * 2.2
    shade = np.maximum(np.clip(hollow * 1.15, 0, 1), np.clip(line, 0, 1) * (0.55 + 0.45 * np.clip((yy - 0.55) * 4, 0, 1)))
    shade = gaussian_filter(np.clip(shade, 0, 1), 0.010 * SIZE) * (1 - grow(lips, 0.02, 1.5))
    ridge = P.stroke(smooth(pt([8, 168, 6, 197, 195, 5, 4])), [0.010, 0.012, 0.012, 0.013, 0.020], 0.012)
    ridge = np.clip(ridge * 1.45, 0, 1)
    wall = both(lambda: P.stroke(smooth(pt([193, 122, 196, 236, 198])), [0.026, 0.020, 0.018, 0.020, 0.018], 0.010))
    wall = np.clip(wall * 1.2, 0, 1) * (1 - ridge)
    b = np.stack([shade, ridge, wall, np.zeros_like(shade)], -1)

    # --- 面3: 唇・唇の内側・頬・まゆ
    lip = np.clip(gaussian_filter(lips, 0.0035 * SIZE), 0, 1)
    dist = np.abs(yy - np.interp(xx, *smooth(pt([61, 78, 80, 13, 310, 308, 291])).T))
    inner = lip * np.exp(-((dist / 0.021) ** 2)) * np.clip(1.25 - (side / 0.105) ** 2, 0, 1)
    lip = lip * (1 - 0.0 * slit)
    cheek = both(lambda: P.blob(uv[[50, 123, 117, 205]].mean(0) + [0.006, -0.012], 0.140, 0.085, -24, 0.85))
    cheek = np.clip(cheek * 0.95, 0, 1) * (1 - grow(eye, 0.012, 2)) * np.clip(gaussian_filter(oval, 0.012 * SIZE) * 2 - 1, 0, 1)
    # まゆ: 色を付けてよい範囲。実際に塗る所は、シェーダーが生えている毛に沿って決めるので、広めに取る
    mid = (smooth(pt(BROW_UP)) + smooth(pt(BROW_LOW))) / 2
    brow = both(lambda: P.stroke(mid, [0.022, 0.034, 0.042, 0.044, 0.036], 0.0080))
    hair = 0.94 + 0.06 * np.sin((xx * np.where(xx < .5, 1, -1) * 0.9 + yy * 0.6) * 2 * np.pi * 85)
    brow = np.clip(brow * 1.12, 0, 1) * hair
    c = np.stack([lip, inner, cheek, brow], -1)

    # --- 面4: まぶたの色・締める色・アイライン・涙袋
    lid = both(lambda: P.polygon(np.vstack([smooth(pt(EYE_UP)), smooth(lerp(LID1, LID2, 0.66))[::-1]]), 0.016))
    # 目頭の側は薄くする。同じ濃さで塗ると、色の板を貼ったように見える
    lid = lid * (0.45 + 0.55 * np.clip((side - 0.075) / 0.085, 0, 1))
    shadow = np.clip(lid * 1.3, 0, 1) * (1 - grow(eye, 0.0015, 1.2)) * (1 - 0.75 * brow_shape)
    outer = lambda: np.clip((0.5 - xx - 0.105) / 0.10, 0, 1)
    deep = both(lambda: np.clip(P.polygon(np.vstack([smooth(pt(EYE_UP)), smooth(lerp(LID1, LID2, 0.10))[::-1]]), 0.007) * 1.35, 0, 1) * (0.35 + 0.65 * outer()))
    deep_low = both(lambda: P.stroke(smooth(lerp(EYE_LOW, LOW1, 0.45)[0:5]), [0.012, 0.014, 0.008, 0.003], 0.005) * outer())
    deep = np.maximum(deep, 0.8 * deep_low) * (1 - grow(eye, 0.0012, 1.1))
    up = smooth(pt(EYE_UP))
    edge = up + (smooth(pt(LID1)) - up) * 0.10
    wing = uv[33] + (uv[33] - uv[133]) * [0.20, 0] + [0, -0.012]
    line_pts = np.vstack([[wing], edge])
    liner = both(lambda: P.stroke(line_pts, [0.003, 0.0125, 0.0125, 0.011, 0.009, 0.007, 0.004], 0.0022))
    lash_low = both(lambda: 0.45 * P.stroke(smooth(lerp(EYE_LOW, LOW1, 0.14)[0:5]), [0.006, 0.006, 0.004, 0.002], 0.002))
    liner = np.clip(np.maximum(liner * 1.1, lash_low), 0, 1)
    bag = both(lambda: P.stroke(smooth(lerp(LOW1, LOW2, 0.05)[1:8]), [0.006, 0.013, 0.016, 0.014, 0.007], 0.0055))
    tear = np.clip(bag * 1.2, 0, 1) * (1 - grow(eye, 0.002, 1.3))
    d = np.stack([shadow, deep, liner, tear], -1)
    return [np.clip(m, 0, 1) for m in (a, b, c, d)]


def main():
    v, uv, tri = load(sys.argv[1])
    out = sys.argv[2]
    left = {i: j for i, j in mirror_pairs(v)}
    eyes = []
    for ids in (EYE_UP + EYE_LOW[::-1][1:-1], None):
        eyes.append(ids if ids else [left[i] for i in eyes[0]])
    closed = [set(eyes[0]), set(eyes[1]), set(LIP_IN)]
    outside = np.array([t for t in tri if not any(set(t) <= c for c in closed)], np.uint16)
    eye_fill = np.array([t for t in tri if set(t) <= closed[0] or set(t) <= closed[1]], np.uint16)
    mouth_fill = np.array([t for t in tri if set(t) <= closed[2]], np.uint16)
    top, reach = ring(uv)
    n = len(v)
    extra = []
    for i in range(len(TOP_RING) - 1):
        a, b = TOP_RING[i], TOP_RING[i + 1]
        extra += [[a, b, n + i], [b, n + i + 1, n + i]]
    outside = np.vstack([outside, np.array(extra, np.uint16)])
    with open(f"{out}/mesh.bin", "wb") as f:
        f.write(struct.pack("<5i", n, len(TOP_RING), len(outside), len(eye_fill), len(mouth_fill)))
        f.write(v.astype("<f4").tobytes() + uv.astype("<f4").tobytes())
        f.write(np.array(TOP_RING, "<u2").tobytes() + reach.astype("<f4").tobytes() + top.astype("<f4").tobytes())
        for t in (outside, eye_fill, mouth_fill):
            f.write(t.astype("<u2").tobytes())
    maps = paint(uv)
    raw = b"".join((m * 255 + 0.5).astype(np.uint8).tobytes() for m in maps)
    open(f"{out}/region.bin", "wb").write(zlib.compress(raw, 9))
    print("三角形", len(outside), len(eye_fill), len(mouth_fill), "圧縮後", len(zlib.compress(raw, 9)))
    if "--preview" in sys.argv:
        where = sys.argv[sys.argv.index("--preview") + 1]
        tiles = [m[..., k] for m in maps for k in range(4)]
        sheet = np.vstack([np.hstack(tiles[i:i + 4]) for i in range(0, 16, 4)])
        im = Image.fromarray((sheet * 255).astype(np.uint8)).convert("RGB")
        dr = ImageDraw.Draw(im)
        for k in range(16):
            for t in tri[::1]:
                q = [tuple(uv[i] * SIZE + [k % 4 * SIZE, k // 4 * SIZE]) for i in t]
                dr.line(q + [q[0]], fill=(60, 60, 90))
        im.save(f"{where}/region.png")


def mirror_pairs(v):
    for i, p in enumerate(v):
        yield i, int(np.argmin(((v - p * [-1, 1, 1]) ** 2).sum(1)))


main()
