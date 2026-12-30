#!/usr/bin/env python3
"""顔に付ける飾り3つの絵を描く。どれもこのファイルの式で描いた自作の絵で、外の素材は使わない。

出力: accessory_<id>.bin（RGBA、透明度を掛け終えた色、上の行から、zlib で圧縮）。--preview なら確かめる PNG も。
使い方: python3 make_accessories.py 出力先 [--preview 置き場]
"""
import sys
import zlib

import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.ndimage import gaussian_filter

SS = 3
rng = np.random.default_rng(7)


def layer(w, h):
    return Image.new("RGBA", (w * SS, h * SS), (0, 0, 0, 0))


def down(im, w, h):
    a = np.asarray(im, float) / 255
    a[..., :3] *= a[..., 3:]
    return a.reshape(h, SS, w, SS, 4).mean((1, 3))


def over(base, top):
    return top + base * (1 - top[..., 3:])


def cat():
    w, h = 1024, 512
    out = np.zeros((h, w, 4))
    for side in (0, 1):
        im = layer(512, 512)
        d = ImageDraw.Draw(im)

        def P(x, y):
            x = x if side == 0 else 1 - x
            return x * 512 * SS, y * 512 * SS

        # 耳の外形。左の耳は、先が少し外（左）へ寄る。
        t = np.linspace(0, 1, 40)
        def curve(a, b, c, e):
            a, b, c, e = map(np.array, (a, b, c, e))
            return [tuple((1 - s) ** 3 * a + 3 * (1 - s) ** 2 * s * b + 3 * (1 - s) * s * s * c + s ** 3 * e) for s in t]
        outer = curve((.10, .93), (.10, .55), (.22, .22), (.36, .07)) + curve((.36, .07), (.58, .16), (.82, .50), (.93, .88))
        inner = curve((.25, .90), (.24, .62), (.30, .38), (.385, .24)) + curve((.385, .24), (.53, .36), (.70, .60), (.76, .88))
        base = (62, 48, 44)

        def hair(pts, color, n, length, spread, width, inward):
            """外形に沿って、毛を1本ずつ描く。"""
            pts = np.array(pts)
            c = np.array([.48, .72])
            for _ in range(n):
                i = rng.integers(0, len(pts) - 1)
                p = pts[i] + (pts[i + 1] - pts[i]) * rng.random()
                tip = np.array([.36, .02])
                dirv = (tip - p) * 0.8 + (p - c) * (0.6 if not inward else -0.7)
                dirv /= np.linalg.norm(dirv) + 1e-6
                a = rng.normal(0, spread)
                dirv = np.array([dirv[0] * np.cos(a) - dirv[1] * np.sin(a), dirv[0] * np.sin(a) + dirv[1] * np.cos(a)])
                q = p + dirv * length * rng.uniform(.5, 1.2)
                k = rng.uniform(.80, 1.25)
                col = tuple(int(min(255, v * k)) for v in color) + (235,)
                nrm = np.array([-dirv[1], dirv[0]]) * width * rng.uniform(.6, 1.2)
                d.polygon([P(*(p - nrm)), P(*(p + nrm)), P(*q)], fill=col)

        d.polygon([P(*p) for p in outer], fill=base + (255,))
        # 面の毛並み
        for _ in range(5200):
            p = np.array([rng.uniform(.08, .95), rng.uniform(.06, .95)])
            q = p + (np.array([.36, .0]) - p) * rng.uniform(.03, .08) + rng.normal(0, .004, 2)
            shade = rng.uniform(.75, 1.5) * (1.25 - .45 * p[1])
            d.line([P(*p), P(*q)], fill=tuple(int(min(255, v * shade)) for v in base) + (150,), width=SS)
        mask = Image.new("L", im.size)
        ImageDraw.Draw(mask).polygon([P(*p) for p in outer], fill=255)
        im.putalpha(Image.fromarray(np.minimum(np.asarray(im.getchannel("A")), np.asarray(mask))))
        d = ImageDraw.Draw(im)
        hair(outer, base, 2600, .055, .28, .0030, False)
        # 内側。奥ほど濃い桃色
        glow = Image.new("RGBA", im.size)
        g = np.zeros((512 * SS, 512 * SS, 4))
        yy, xx = np.mgrid[0:512 * SS, 0:512 * SS] / (512 * SS)
        xx = xx if side == 0 else 1 - xx
        depth = np.exp(-(((xx - .47) / .22) ** 2 + ((yy - .80) / .38) ** 2))
        g[..., 0], g[..., 1], g[..., 2] = 240 - 52 * depth, 178 - 74 * depth, 172 - 66 * depth
        m2 = Image.new("L", im.size)
        ImageDraw.Draw(m2).polygon([P(*p) for p in inner], fill=255)
        g[..., 3] = np.asarray(m2.filter(ImageFilter.GaussianBlur(5 * SS)))
        im = Image.alpha_composite(im, Image.fromarray(g.astype(np.uint8)))
        d = ImageDraw.Draw(im)
        hair(inner[:26], (240, 222, 212), 360, .15, .20, .0024, True)
        hair(inner[54:], (240, 222, 212), 260, .12, .20, .0022, True)
        hair(inner[14:66], base, 900, .05, .30, .0026, True)
        a = down(im, 512, 512)
        # 根元は髪になじませる
        y = np.linspace(0, 1, 512)[:, None, None]
        a = a * np.clip((0.95 - y) / 0.10, 0, 1) ** 1.2
        # 左上からの光
        x = np.linspace(0, 1, 512)[None, :, None]
        a[..., :3] *= 1.10 - 0.22 * (y[..., :1] * 0.7 + 0.3 * x[..., :1])
        out[:, side * 512:(side + 1) * 512] = a
    return out


def glasses():
    w, h = 1024, 512
    # 前は上半分（横 16.4cm × 縦 8.2cm）、つるは下の 1/4
    out = np.zeros((h, w, 4))
    yy, xx = np.mgrid[0:256 * SS, 0:1024 * SS] / SS
    X = (xx - 512) / (1024 / 16.4)
    # 前の板は縦 8.2cm を 256 画素で持つので、縦横の縮尺をそろえる
    Y = (yy - 128) / (256 / 8.2)
    def ring_at(cx):
        r = np.hypot((X - cx) / 1.0, (Y - 0.15) / 0.96)
        ang = np.arctan2(Y, X - cx)
        return r, ang
    R, T = 2.72, 0.115
    rgb = np.zeros((256 * SS, 1024 * SS, 3))
    alpha = np.zeros((256 * SS, 1024 * SS))
    def paint(cov, color):
        nonlocal rgb, alpha
        cov = cov[..., None]
        rgb = np.asarray(color) * cov + rgb * (1 - cov)
        alpha = cov[..., 0] + alpha * (1 - cov[..., 0])
    soft = 0.028
    line = lambda d, half: np.clip((half - d) / soft + 0.5, 0, 1)
    gold = lambda u, ang: np.stack([0.60 + 0.42 * u, 0.42 + 0.50 * u, 0.20 + 0.60 * u], -1)
    # 肌に落ちる影
    sh = np.zeros_like(alpha)
    for cx in (-3.28, 3.28):
        r, _ = ring_at(cx)
        sh = np.maximum(sh, line(np.abs(np.hypot(X - cx, (Y - 0.45) / .96) - R), 0.16))
    paint(gaussian_filter(sh, 7 * SS) * 0.34, (0.20, 0.10, 0.08))
    for cx in (-3.28, 3.28):
        r, ang = ring_at(cx)
        inside = np.clip((R - r) / soft + .5, 0, 1)
        # レンズ: ごく薄い色と、斜めの光
        glare = np.exp(-(((X - cx) * .75 + Y * .66 + 1.05) / .34) ** 2) * .20 + np.exp(-(((X - cx) * .75 + Y * .66 + .38) / .12) ** 2) * .14
        glare = glare * np.clip((R - r) / 0.5, 0, 1)
        paint(inside * 0.05, (0.55, 0.62, 0.70))
        paint(inside * glare, (1.0, 1.0, 1.0))
        d = np.abs(r - R)
        roundness = np.sqrt(np.clip(1 - (d / T) ** 2, 0, 1))
        lit = 0.45 + 0.35 * roundness + 0.35 * np.cos(ang + 2.2) + 0.55 * np.exp(-((ang + 2.25) / .28) ** 2) + .35 * np.exp(-((ang - .9) / .22) ** 2)
        edge = (r - R) / T
        lit = np.clip(lit - 0.25 * np.clip(edge, 0, 1), 0, 1.2)
        paint(line(d, T), gold(lit - .25, ang))
    # 鼻の橋
    bx = np.clip(1 - (X / 0.62) ** 2, 0, 1)
    by = -0.62 - 0.32 * np.sqrt(bx)
    d = np.abs(Y - by)
    b = line(d, 0.10) * (np.abs(X) < 0.60)
    paint(b, gold(np.clip(.45 + .5 * np.sqrt(np.clip(1 - (d / .10) ** 2, 0, 1)), 0, 1), 0))
    # 外の金具
    for s in (-1, 1):
        d = np.hypot(np.maximum(np.abs(X * s - 6.55) - .75, 0), Y + 0.72)
        paint(line(d, 0.13), gold(np.clip(.35 + .5 * np.sqrt(np.clip(1 - (d / .13) ** 2, 0, 1)), 0, 1), 0))
    # paint は重ねた色を透明度込みで持つ
    im = np.concatenate([rgb, alpha[..., None]], -1)
    im = im.reshape(256, SS, 1024, SS, 4).mean((1, 3))
    out[:256] = im
    y = (np.arange(128) - 64) / 64 * 0.8
    d = np.abs(y - 0.0)
    cov = np.clip((0.12 - d) / 0.03 + .5, 0, 1)
    lit = .35 + .55 * np.sqrt(np.clip(1 - (d / .13) ** 2, 0, 1))
    col = np.concatenate([gold(lit - .15, 0), np.ones_like(lit)[:, None]], -1) * cov[:, None]
    fade = np.clip((1.0 - np.linspace(0, 1, 1024)) / .25, 0, 1)
    out[384:512] = col[:, None, :] * fade[None, :, None]
    return out


def petal(size, color, dark, waves=0.0):
    """花びら1枚（上向き）。根元が濃く、縁に向かって明るい。"""
    n = size
    y, x = np.mgrid[0:n, 0:n] / (n - 1)
    x = (x - .5) * 2
    v = 1 - y
    width = np.sin(np.clip(v, 0, 1) ** .72 * np.pi) ** .62 * (.86 + waves * np.sin(v * 21))
    d = np.abs(x) / np.maximum(width, 1e-3)
    a = np.clip((1 - d) * n * .10, 0, 1) * (v > .02) * (v < .985)
    shade = np.clip(.15 + .95 * v, 0, 1)
    vein = 1 - .10 * np.exp(-(x / .06) ** 2) - .05 * np.abs(np.sin(x * 15)) * (1 - v)
    side = 1 - .16 * np.clip(x, 0, 1) + .06 * np.clip(-x, 0, 1)
    c = (np.asarray(dark) * (1 - shade[..., None]) + np.asarray(color) * shade[..., None]) * (vein * side)[..., None]
    return Image.fromarray((np.clip(np.concatenate([c, a[..., None]], -1), 0, 1) * 255).astype(np.uint8))


def stamp(im, p, angle, center, scale=(1, 1)):
    """根元を中心に置いて回す。"""
    w, h = int(p.width * scale[0]), int(p.height * scale[1])
    q = p.resize((max(2, w), max(2, h)), Image.LANCZOS)
    big = Image.new("RGBA", (2 * q.height + 8, 2 * q.height + 8))
    big.paste(q, (big.width // 2 - q.width // 2, big.height // 2 - q.height))
    big = big.rotate(-angle, Image.BICUBIC)
    # 重なりの影
    a = big.getchannel("A").filter(ImageFilter.GaussianBlur(3 * SS)).point(lambda v: int(v * .30))
    shadow = Image.merge("RGBA", [Image.new("L", big.size, v) for v in (60, 20, 30)] + [a])
    at = (int(center[0] - big.width / 2), int(center[1] - big.height / 2))
    for part, off in ((shadow, (int(1.5 * SS), int(2.5 * SS))), (big, (0, 0))):
        full = Image.new("RGBA", im.size)
        full.paste(part, (at[0] + off[0], at[1] + off[1]))
        im.alpha_composite(full)


def flowers():
    w, h = 1024, 256
    im = layer(w, h)
    X = lambda x: x * SS
    # 葉
    leaves = []
    for i in range(64):
        x = 26 + (w - 52) * (i + .5) / 64
        up = i % 2 == 0
        leaves.append((x + rng.normal(0, 6), 128 + (-10 if up else 12) + rng.normal(0, 6), (rng.uniform(-60, 60) + (0 if up else 180))))
    greens = [((.55, .70, .42), (.22, .38, .22)), ((.44, .62, .44), (.16, .32, .22)), ((.68, .78, .52), (.32, .46, .26))]
    for x, y, a in leaves:
        c, d = greens[rng.integers(3)]
        s = rng.uniform(.8, 1.15)
        stamp(im, petal(58 * SS, c, d), a, (X(x), X(y)), (.42 * s, s))

    def rose(x, y, r, color, dark):
        rings = [(8, 1.0, .82), (7, .80, .80), (6, .60, .80), (5, .42, .85), (4, .27, .9)]
        turn = rng.uniform(0, 360)
        for k, (n, reach, wide) in enumerate(rings):
            t = k / (len(rings) - 1)
            col = tuple(np.array(color) * (1 - .30 * t) + np.array(dark) * .30 * t)
            p = petal(int(r * SS), col, dark, .03)
            for i in range(n):
                stamp(im, p, turn + 360 * i / n + k * 23 + rng.normal(0, 4), (X(x), X(y)), (wide * reach ** .55, reach * rng.uniform(.93, 1.05)))

    def daisy(x, y, r):
        p = petal(int(r * SS), (1.0, .985, .96), (.86, .84, .80))
        turn = rng.uniform(0, 30)
        for i in range(15):
            stamp(im, p, turn + 24 * i + rng.normal(0, 3), (X(x), X(y)), (.34, rng.uniform(.92, 1.06)))
        dd = ImageDraw.Draw(im)
        q = r * .30
        dd.ellipse([X(x - q), X(y - q), X(x + q), X(y + q)], fill=(222, 164, 52, 255))
        for _ in range(130):
            a, m = rng.uniform(0, 2 * np.pi), q * np.sqrt(rng.random())
            px, py = x + m * np.cos(a), y + m * np.sin(a)
            v = rng.uniform(.8, 1.2) * (1.15 - .4 * m / q)
            dd.ellipse([X(px - 1.2), X(py - 1.2), X(px + 1.2), X(py + 1.2)], fill=(int(min(255, 236 * v)), int(min(255, 176 * v)), int(60 * v), 255))

    pink, pink2 = ((.98, .78, .79), (.80, .36, .44)), ((.99, .88, .84), (.88, .56, .52))
    cream, coral = ((1.0, .955, .87), (.90, .72, .52)), ((.98, .66, .56), (.78, .28, .26))
    kinds = [cream, coral, pink2, pink, cream, pink, pink2, coral, cream]
    centers = np.linspace(56, w - 56, 17)
    order = sorted(range(17), key=lambda i: -abs(i - 8))
    for i in order:
        x = centers[i]
        y = 128 + (9 if i % 2 else -7)
        big = 1 - .22 * abs(i - 8) / 8
        if i % 2 == 0:
            rose(x, y, 54 * big + 6, *kinds[(i // 2) % len(kinds)])
        else:
            daisy(x, y, 38 * big + 4)
    # 小さい実
    dd = ImageDraw.Draw(im)
    for _ in range(46):
        x, y, r = rng.uniform(40, w - 40), 128 + rng.choice([-1, 1]) * rng.uniform(34, 58), rng.uniform(3, 5.5)
        dd.ellipse([X(x - r), X(y - r), X(x + r), X(y + r)], fill=(206, 84, 88, 255))
        dd.ellipse([X(x - r * .5), X(y - r * .6), X(x), X(y - r * .1)], fill=(248, 190, 186, 255))
    return down(im, w, h)


def main():
    out = sys.argv[1]
    for name, make in (("cat", cat), ("glasses", glasses), ("flowers", flowers)):
        a = np.clip(make(), 0, 1)
        raw = zlib.compress((a * 255 + .5).astype(np.uint8).tobytes(), 9)
        open(f"{out}/accessory_{name}.bin", "wb").write(raw)
        print(name, a.shape, len(raw))
        if "--preview" in sys.argv:
            bg = np.full(a.shape[:2] + (3,), .55)
            Image.fromarray(((a[..., :3] + bg * (1 - a[..., 3:])) * 255).clip(0, 255).astype(np.uint8)).save(f"{sys.argv[-1]}/acc_{name}.png")


main()
