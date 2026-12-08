"""Renders the lock screen's centre amethyst (assets/lock/gem.png).

The stone has the lock's original shape (a tall diamond whose crown peaks a
little above centre) and is shaded as cut crystal: per-facet normals, light
absorbed through the stone's depth (amethyst purple), refracted inner veins
and inclusions, Fresnel reflection of a soft sky, specular highlights, lit
facet edges and a few glints.

    python3 tool/render_gem.py assets/lock/gem.png
"""
import sys

import numpy as np
from PIL import Image

W, H = 400, 580          # output size (s units: x -1..1, y -1.45..1.45)
SS = 3                   # supersampling
rng = np.random.default_rng(7)


def value_noise(shape, cells, seed):
    r = np.random.default_rng(seed)
    g = r.random((cells + 3, cells + 3))
    ys, xs = np.mgrid[0:shape[0], 0:shape[1]].astype(float)
    return ys, xs, g


def fbm(x, y, octaves=5, seed=0):
    """Smooth value-noise fbm sampled at arbitrary float coords."""
    total = np.zeros_like(x)
    amp, freq, norm = 1.0, 1.0, 0.0
    for o in range(octaves):
        r = np.random.default_rng(seed * 31 + o)
        n = 64
        g = r.random((n, n))
        fx, fy = x * freq + 17.3 * o, y * freq + 9.1 * o
        ix, iy = np.floor(fx).astype(int), np.floor(fy).astype(int)
        tx, ty = fx - ix, fy - iy
        tx, ty = tx * tx * (3 - 2 * tx), ty * ty * (3 - 2 * ty)
        ix0, iy0 = ix % n, iy % n
        ix1, iy1 = (ix + 1) % n, (iy + 1) % n
        a = g[iy0, ix0] * (1 - tx) + g[iy0, ix1] * tx
        b = g[iy1, ix0] * (1 - tx) + g[iy1, ix1] * tx
        total += (a * (1 - ty) + b * ty) * amp
        norm += amp
        amp *= 0.5
        freq *= 2.03
    return total / norm


def norm3(v):
    return v / np.linalg.norm(v, axis=-1, keepdims=True)


def main(out):
    w, h = W * SS, H * SS
    ys, xs = np.mgrid[0:h, 0:w].astype(float)
    x = (xs + 0.5) / w * 2 - 1                 # -1..1
    y = ((ys + 0.5) / h * 2 - 1) * 1.45        # -1.45..1.45

    # 3D cut: girdle corners at z=0, crown apex slightly above centre,
    # edge midpoints raised a little so each side is two facets.
    T, R, B, L = [np.array(p, float) for p in [(0, -1.45, 0), (1, 0, 0), (0, 1.45, 0), (-1, 0, 0)]]
    M = np.array([0, -0.15, 0.95])
    girdle = [T, R, B, L]
    mids = []
    for i in range(4):
        a, b = girdle[i], girdle[(i + 1) % 4]
        m = (a + b) / 2
        m = m - (m - np.array([0, -0.15, 0])) * 0.04  # pulled in a touch
        m[2] = 0.2
        mids.append(m)
    tris = []
    for i in range(4):
        tris.append((M, girdle[i], mids[i]))
        tris.append((M, mids[i], girdle[(i + 1) % 4]))

    inside = (np.abs(x) + np.abs(y) / 1.45) <= 1.0
    N = np.zeros((h, w, 3))
    Z = np.zeros((h, w))
    E = np.full((h, w), 9.0)        # distance to the nearest facet edge
    face = np.full((h, w), -1)
    for k, (a, b, c) in enumerate(tris):
        # Barycentric in the xy projection.
        v0, v1 = b[:2] - a[:2], c[:2] - a[:2]
        d = v0[0] * v1[1] - v1[0] * v0[1]
        px, py = x - a[0], y - a[1]
        u = (px * v1[1] - v1[0] * py) / d
        v = (v0[0] * py - px * v0[1]) / d
        wgt = 1 - u - v
        m = (u >= -1e-4) & (v >= -1e-4) & (wgt >= -1e-4) & inside & (face < 0)
        n = np.cross(b - a, c - a)
        n = n / np.linalg.norm(n)
        if n[2] < 0:
            n = -n
        N[m] = n
        Z[m] = (wgt * a[2] + u * b[2] + v * c[2])[m]
        # Edge distance in the projection (approx, scaled to s units).
        for p0, p1 in [(a, b), (b, c), (c, a)]:
            e = p1[:2] - p0[:2]
            t = np.clip(((x - p0[0]) * e[0] + (y - p0[1]) * e[1]) / (e @ e), 0, 1)
            dd = np.hypot(x - p0[0] - t * e[0], y - p0[1] - t * e[1])
            E = np.where(m, np.minimum(E, dd), E)
        face[m] = k

    V = np.array([0, 0, 1.0])
    Ld = norm3(np.array([-0.45, -0.75, 0.9]))
    Hh = norm3(Ld + V)
    ndv = np.clip(N @ V, 0, 1)
    ndl = np.clip(N @ Ld, 0, 1)
    ndh = np.clip(N @ Hh, 0, 1)
    fres = 0.04 + 0.96 * (1 - ndv) ** 5

    # Refraction: look "into" the stone along the bent ray; inner structure
    # is sampled at the offset position, so each facet shows its own view.
    off = N[..., :2] * 0.9
    qx, qy = x + off[..., 0] + face * 0.37, y + off[..., 1] - face * 0.21
    veins = 1 - np.abs(fbm(qx * 2.2, qy * 2.2, 5, 3) * 2 - 1)   # ridged
    veins = veins ** 6
    cloud = fbm(qx * 1.3 + 4, qy * 1.3, 4, 5)
    inclusions = (fbm(qx * 9, qy * 9, 2, 11) > 0.74).astype(float) * 0.5

    # Depth of stone the light crosses: thicker toward the middle.
    rr = np.abs(x) + np.abs(y) / 1.45
    depth = 0.35 + Z * 0.9 + (1 - rr) * 0.9 + cloud * 0.5
    k = np.array([0.95, 2.6, 0.35])            # amethyst: green absorbed most
    body = np.exp(-depth[..., None] * k[None, None, :])
    # Light bouncing back out through the pavilion (the inner glow).
    inner = np.exp(-((x * 0.9) ** 2 + ((y + 0.1) / 1.3) ** 2) * 2.2)
    # Light coming back out through each facet depends on where its bent ray
    # points: a few bright "windows" give each facet its own brightness,
    # which is what makes cut stone sparkle rather than glow evenly.
    D = norm3(N * np.array([1.9, 1.9, 1.0]) - V[None, None, :] * 0.2)
    lobes = [((-0.55, -0.55, 0.62), 0.10, 1.6), ((0.6, -0.2, 0.75), 0.07, 1.1),
             ((-0.2, 0.7, 0.68), 0.09, 0.8), ((0.35, 0.55, 0.75), 0.05, 0.5)]
    win = np.zeros((h, w))
    for d0, wd, st in lobes:
        d0 = np.array(d0) / np.linalg.norm(d0)
        win += st * np.exp(-(1 - D @ d0) / wd)
    shade = 0.22 + 1.9 * win * (0.7 + 0.6 * cloud)
    # Pavilion facets seen through the crown: a kaleidoscope of flat
    # patches with sharp borders, different on every crown facet.
    px2, py2 = x * 0.8 - N[..., 0] * 1.6, (y + 0.15) * 0.6 - N[..., 1] * 1.6
    ang = np.arctan2(py2, px2)
    sect = np.floor((ang + np.pi) / (2 * np.pi) * 12).astype(int)
    ring = (np.hypot(px2, py2) > 0.55).astype(int)
    hsh = ((sect * 7 + ring * 5 + face * 3) % 11) / 10.0
    shade *= 0.55 + 0.9 * hsh
    col = body * shade[..., None] * (0.6 + 0.9 * inner[..., None]) * np.array([1.0, 0.8, 1.2])
    col += (veins * 0.6)[..., None] * np.array([0.8, 0.45, 1.0]) * shade[..., None]
    col += inclusions[..., None] * 0.0 * np.array([0.6, 0.45, 0.8]) * inner[..., None]

    # Sky reflected in the facets (lavender above, dark below).
    Rv = 2 * ndv[..., None] * N - V
    sky = np.clip(-Rv[..., 1] * 0.6 + 0.45, 0, 1)
    env = (sky ** 2)[..., None] * np.array([0.95, 0.85, 1.0])
    col = col * (1 - fres[..., None]) + env * fres[..., None] * 1.6

    # Specular highlights: sharp and broad.
    col += (ndh ** 90)[..., None] * 1.6 * np.array([1.0, 0.95, 1.0])
    col += (ndh ** 10)[..., None] * 0.22 * np.array([0.9, 0.7, 1.0])

    # Facet edges catch light where they face it, darken otherwise.
    edge = np.exp(-(E / 0.022) ** 2)
    lit = np.clip(ndl * 1.4 - 0.2, 0, 1)
    col += (edge * (0.25 + 0.75 * lit))[..., None] * np.array([0.95, 0.8, 1.0]) * 0.9
    # Dark rim at the girdle.
    rim = np.exp(-((1 - rr) / 0.035) ** 2)
    col = col * (1 - rim[..., None] * 0.55) + rim[..., None] * np.array([0.55, 0.35, 0.75]) * 0.35

    # A few glints on bright edges.
    for gx, gy, gs in [(-0.16, -0.68, 0.09)]:
        dx, dy = x - gx, y - gy
        star = np.exp(-(dx ** 2 + dy ** 2) / (gs * 0.18) ** 2) * 1.5
        star += np.exp(-(dx / (gs * 1.2)) ** 2 - (dy / (gs * 0.08)) ** 2) * 0.8
        star += np.exp(-(dx / (gs * 0.08)) ** 2 - (dy / (gs * 1.2)) ** 2) * 0.8
        col += star[..., None]

    # Tone map and write.
    col = 1 - np.exp(-col * 1.8)
    col = np.clip(col, 0, 1) ** (1 / 1.1)
    alpha = inside.astype(float)
    rgba = np.dstack([col * alpha[..., None], alpha])
    img = Image.fromarray((rgba * 255).astype(np.uint8), 'RGBA')
    img = img.resize((W, H), Image.LANCZOS)
    # Un-premultiply after the downsample.
    a = np.asarray(img).astype(float)
    al = a[..., 3:4] / 255
    a[..., :3] = np.where(al > 0, a[..., :3] / np.maximum(al, 1e-3), 0)
    Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), 'RGBA').save(out)


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'gem.png')
