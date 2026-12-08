"""Renders the lock screen's centre amethyst (assets/lock/gem.png).

The stone keeps the lock's own cut (a tall diamond, four facets meeting a
little above centre). Each facet is surfaced with crystal material sampled
from the matching facet of the amethyst in the app icon (stretched with an
affine map, edges avoided), then re-lit: crisp facet edges, a dark girdle
rim, a sheen on the lit facets, fine grain and a glint.

    python3 tool/render_gem.py <icon.png> <out.png>
"""
import sys

import numpy as np
from PIL import Image, ImageFilter
from scipy.ndimage import map_coordinates

W, H = 400, 580          # output; gem spans x -1..1, y -1.45..1.45 (s units)
SS = 2

# Where the icon's gem sits in the icon (corners: top, right, bottom, left).
ICON_QUAD = [(622, 415), (697, 467), (672, 555), (587, 482)]
RW, RH = 800, 1000       # rectified gem texture size
# In the rectified gem: the icon's own facets meet at APEX.
APEX, TOP, RIGHT, BOTTOM, LEFT = (380, 470), (410, 20), (750, 560), (340, 980), (20, 530)


def rectify(icon):
    q = np.array(ICON_QUAD, float)
    c = q.mean(0)
    q = c + (q - c) * 0.92
    out = [(RW / 2, 0), (RW, RH / 2), (RW / 2, RH), (0, RH / 2)]
    a, b = [], []
    for (x, y), (u, v) in zip(out, q):
        a.append([x, y, 1, 0, 0, 0, -u * x, -u * y]); b.append(u)
        a.append([0, 0, 0, x, y, 1, -v * x, -v * y]); b.append(v)
    co = np.linalg.solve(np.array(a), np.array(b))
    g = icon.transform((RW, RH), Image.PERSPECTIVE, tuple(co), Image.BICUBIC)
    return np.asarray(g.filter(ImageFilter.UnsharpMask(3, 80, 2))).astype(float) / 255


def main(icon_path, out):
    tex = rectify(Image.open(icon_path).convert('RGB'))
    w, h = W * SS, H * SS
    ys, xs = np.mgrid[0:h, 0:w].astype(float)
    x = (xs + 0.5) / w * 2 - 1
    y = ((ys + 0.5) / h * 2 - 1) * 1.45

    M, T, R, B, L = (0, -0.15), (0, -1.45), (1, 0), (0, 1.45), (-1, 0)
    # My facets and the icon facet each samples from (shrunk off its edges).
    facets = [((M, T, L), (APEX, TOP, LEFT), 0.95),
              ((M, R, T), (APEX, RIGHT, TOP), 0.97),
              ((M, L, B), (APEX, LEFT, BOTTOM), 1.0),
              ((M, B, R), (APEX, BOTTOM, RIGHT), 0.8)]
    inside = (np.abs(x) + np.abs(y) / 1.45) <= 1.0
    col = np.zeros((h, w, 3))
    edge_d = np.full((h, w), 9.0)
    for (a, b, c), src, gain in facets:
        a, b, c = map(np.array, (a, b, c))
        v0, v1 = b - a, c - a
        d = v0[0] * v1[1] - v1[0] * v0[1]
        px, py = x - a[0], y - a[1]
        u = (px * v1[1] - v1[0] * py) / d
        v = (v0[0] * py - px * v0[1]) / d
        w0 = 1 - u - v
        m = (u >= -1e-3) & (v >= -1e-3) & (w0 >= -1e-3) & inside
        s = np.array(src, float)
        s = s.mean(0) + (s - s.mean(0)) * 0.84
        sx = w0 * s[0, 0] + u * s[1, 0] + v * s[2, 0]
        sy = w0 * s[0, 1] + u * s[1, 1] + v * s[2, 1]
        for ch in range(3):
            sample = map_coordinates(tex[..., ch], [sy, sx], order=3, mode='nearest')
            col[..., ch] = np.where(m, np.clip(sample, 0, 1) * gain, col[..., ch])
        for p0, p1 in [(a, b), (b, c), (c, a)]:
            e = p1 - p0
            t = np.clip(((x - p0[0]) * e[0] + (y - p0[1]) * e[1]) / (e @ e), 0, 1)
            dd = np.hypot(x - p0[0] - t * e[0], y - p0[1] - t * e[1])
            edge_d = np.where(m, np.minimum(edge_d, dd), edge_d)

    # Fine grain inside the crystal so it stays crisp when enlarged.
    rng = np.random.default_rng(3)
    grain = Image.fromarray((rng.random((h // 2, w // 2)) * 255).astype(np.uint8)).resize((w, h), Image.BICUBIC)
    grain = np.asarray(grain.filter(ImageFilter.GaussianBlur(1.2))).astype(float) / 255 - 0.5
    col *= 1 + grain[..., None] * 0.16

    # Sheen across the upper-left facets (light from the top left).
    sheen = np.exp(-(((x + 0.25) * 0.9 + (y + 0.6) * 0.45) ** 2) / 0.08) * (y < -0.1)
    col += sheen[..., None] * np.array([0.35, 0.28, 0.4]) * 0.5

    # Crisp facet edges: a bright line with a darker shadow beside it.
    col += np.exp(-(edge_d / 0.012) ** 2)[..., None] * np.array([0.9, 0.75, 1.0]) * 0.55
    col *= 1 - np.exp(-((edge_d - 0.03) / 0.018) ** 2)[..., None] * 0.18
    # Dark girdle rim and a thin light rim outside it.
    rr = np.abs(x) + np.abs(y) / 1.45
    col *= 1 - np.exp(-((1 - rr) / 0.03) ** 2)[..., None] * 0.45
    col += np.exp(-((1 - rr - 0.008) / 0.008) ** 2)[..., None] * np.array([0.7, 0.55, 0.85]) * 0.5

    # Glint where the upper facets meet.
    gx, gy = x + 0.18, y + 0.62
    star = np.exp(-(gx ** 2 + gy ** 2) / 0.0006) * 1.2
    star += np.exp(-(gx / 0.13) ** 2 - (gy / 0.008) ** 2) * 0.6 + np.exp(-(gx / 0.008) ** 2 - (gy / 0.13) ** 2) * 0.6
    col += star[..., None]

    col = np.clip(col, 0, 1)
    rgba = np.dstack([col * inside[..., None], inside.astype(float)])
    img = Image.fromarray((rgba * 255).astype(np.uint8), 'RGBA').resize((W, H), Image.LANCZOS)
    a = np.asarray(img).astype(float)
    al = a[..., 3:4] / 255
    a[..., :3] = np.where(al > 0, a[..., :3] / np.maximum(al, 1e-3), 0)
    Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), 'RGBA').save(out)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
