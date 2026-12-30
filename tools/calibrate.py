"""Measure camera tone curves and compare ColorChecker photographs in sRGB."""
import argparse
import io
import mmap
from pathlib import Path
import re
import sys
import warnings

import numpy as np
import rawpy
from PIL import Image, ImageCms, ImageOps
from scipy.ndimage import gaussian_filter, map_coordinates
from scipy.optimize import least_squares, minimize

GREY = .184
XYZ = np.array([[.4124564, .3575761, .1804375], [.2126729, .7151522, .0721750],
                [.0193339, .1191920, .9503041]])
Y = XYZ[1]
Image.MAX_IMAGE_PIXELS = 64_000_000
warnings.simplefilter("error", Image.DecompressionBombWarning)
PATCHES = ("dark-skin light-skin blue-sky foliage blue-flower bluish-green orange "
           "purplish-blue moderate-red purple yellow-green orange-yellow blue green red "
           "yellow magenta cyan white N8 N6.5 N5 N3.5 black").split()


def check_file(path):
    if not path.is_file() or not 0 < path.stat().st_size <= 512 << 20:
        raise ValueError(f"{path}: expected a nonempty regular file up to 512 MiB")


def photo(source):
    if isinstance(source, Path):
        check_file(source)
    with Image.open(source, formats=["JPEG", "PNG", "TIFF"]) as im:
        rgb = ImageOps.exif_transpose(im).convert("RGB")
        if profile := im.info.get("icc_profile"):
            rgb = ImageCms.profileToProfile(rgb, io.BytesIO(profile), ImageCms.createProfile("sRGB"))
        return np.asarray(rgb)


def preview(path):
    # LibRaw may pick a smaller thumbnail. Rank JPEG headers before decoding pixels.
    with path.open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
        candidates = []
        for match in re.finditer(b"\xff\xd8\xff", data):
            start = match.start()
            try:
                with Image.open(io.BytesIO(data[start:start + 262144]), formats=["JPEG"]) as im:
                    candidates.append((im.width * im.height, start))
            except OSError:
                continue
        for _, start in sorted(candidates, reverse=True):
            try:
                return photo(io.BytesIO(data[start:start + (128 << 20)]))
            except OSError:
                continue
    raise ValueError("no readable embedded JPEG, supply a matching JPEG")


def develop(path):
    with rawpy.RawPy() as raw:
        raw.open_file(str(path))
        s = raw.sizes
        if s.raw_width * s.raw_height > Image.MAX_IMAGE_PIXELS:
            raise ValueError("RAW too large")
        raw.unpack()
        # Keep the recorded white level, even when the brightest pixel is below it.
        a = raw.postprocess(use_camera_wb=True, no_auto_bright=True, adjust_maximum_thr=0,
                            output_color=rawpy.ColorSpace.sRGB, output_bps=16, gamma=(1, 1),
                            highlight_mode=rawpy.HighlightMode.Clip, user_flip=0)
        x, y = s.crop_left_margin - s.left_margin, s.crop_top_margin - s.top_margin
        if min(x, y) >= 0 and min(s.crop_width, s.crop_height) > 0:
            return a[y:y+s.crop_height, x:x+s.crop_width]
        return a


def linear(a):
    v = a.astype(float) / np.iinfo(a.dtype).max
    if a.dtype == np.uint16:
        return v
    return np.where(v <= .04045, v / 12.92, ((v + .055) / 1.055)**2.4)


def align(raw, jpg):
    # Work in pixel-centre coordinates. Fit a similarity transform after quarter turns.
    def thumb(im):
        h, w = im.shape[:2]
        rows, cols = [((np.arange(min(n, 512)) + .5) * n / min(n, 512)).astype(int) for n in (h, w)]
        luma = linear(im[np.ix_(rows, cols)]) @ Y
        small = Image.fromarray(luma.astype("f")).resize((112, 112), Image.Resampling.BILINEAR)
        return np.log(.004 + np.asarray(small))

    ref, target = thumb(raw), thumb(jpg)
    grid = (np.mgrid[0:112, 0:112].reshape(2, -1) + .5) / 112 - .5
    size = np.array(jpg.shape[:2])
    if min(size) < 64 or min(raw.shape[:2]) < 128:
        raise ValueError("images too small for alignment")

    def score(p):
        coords = grid * ratio[:, None] * p[0] + p[1:, None]
        sample = map_coordinates(rotated, coords * 112 + 55.5, order=1, mode="nearest")
        if np.ptp(sample) < 1e-6 or np.ptp(target) < 1e-6:
            return 0.
        return np.corrcoef(target.ravel(), sample)[0, 1]

    trials = []
    for k in range(4):
        rotated = np.rot90(ref, k)
        shape = np.array(np.rot90(raw, k).shape[:2])
        ratio = size / shape
        ratio /= ratio.max()
        trials.append((score(np.array([1., 0, 0])), k, shape, ratio))
    _, k, shape, ratio = max(trials, key=lambda t: t[0])
    rotated = np.rot90(ref, k)
    fit = minimize(lambda p: -score(p), [1., 0, 0], method="Powell",
                   bounds=[(.85, 1.15), (-.08, .08), (-.08, .08)])
    if not np.isfinite(fit.fun) or -fit.fun < .80:
        raise ValueError(f"pair does not match (low correlation {-fit.fun:.3f})")
    scale = fit.x[0] * min(shape / size)
    return np.rot90(raw, k), scale, shape * (.5 + fit.x[1:]) - size * scale / 2


def blocks(raw, jpg):
    raw, scale, origin = align(raw, jpg)
    # Eight samples along each edge of a 32-pixel RAW block, also for small previews.
    start = np.maximum(origin, 0)
    end = np.minimum(origin + scale * np.array(jpg.shape[:2]), raw.shape[:2])
    h, w = ((end - start) // 32).astype(int)
    axes = [s + 2 + np.arange(8*n)*4 for s, n in zip(start, (h, w))]

    def measure(im, pos):
        a = linear(im[np.ix_(*(v.astype(int) for v in pos))])
        a = a.reshape(h, 8, w, 8, 3).transpose(0, 2, 1, 3, 4).reshape(-1, 64, 3)
        rgb = a.mean(1)
        lum = rgb @ Y
        good = (lum > .008) & (rgb.min(1) > .30 * rgb.max(1))
        good &= (a @ Y).std(1) < .16 * lum
        good &= (a.max((1, 2)) < .99) & (a.min((1, 2)) > 0)
        return lum, good

    x, a = measure(raw, axes)
    y, b = measure(jpg, [(v-o)/scale for v, o in zip(axes, origin)])
    use = a & b
    if use.sum() < 20 or np.ptp(np.log2(x[use])) < 1:
        raise ValueError("too few usable blocks or insufficient tonal range")
    return x[use], y[use]


def scene(y, c, top):
    return GREY * (y / (top-y) * (top-GREY) / GREY)**(1/c)


def fit_curve(pairs):
    x, y = np.hstack(pairs)
    ids = np.repeat(np.arange(len(pairs)), [len(a) for a, _ in pairs])

    def error(p):
        return np.log2(scene(y, *p[:2]) / x) - p[2:][ids]

    n = len(pairs)
    fit = least_squares(error, [1.55, 1.03] + [.53]*n, loss="soft_l1", f_scale=.1,
                        bounds=([.2, 1.00001] + [-10]*n, [6, 3] + [10]*n))
    if not fit.success:
        raise ValueError("curve fit did not converge")
    return fit.x, np.abs(fit.fun), x * 2**fit.x[2:][ids], y, fit.active_mask


def camera(args):
    files = ([(args.dng, args.jpg)] if args.dng else []) + args.raw
    if not files or any(len(pair) > 2 for pair in files):
        raise ValueError("give a DNG [JPEG] or repeat --raw DNG [JPEG]")
    pairs = []
    for path, *other in files:
        check_file(path)
        try:
            jpg = photo(other[0]) if other and other[0] else preview(path)
            pairs.append(blocks(develop(path), jpg))
        except (ValueError, OSError, rawpy.LibRawError) as e:
            raise ValueError(f"{path}: {e}") from e
    p, errors, measured, y, bounds = fit_curve(pairs)
    print(f"c = {p[0]:.5f}  top = {p[1]:.5f}")
    for name, bound in zip(["c", "top"], bounds):
        if bound:
            print(f"Warning: {name} reached its {'lower' if bound < 0 else 'upper'} bound.")
    for (path, *_), (x, _), ev in zip(files, pairs, p[2:]):
        print(f"{path.name}: {len(x)} blocks, RAW lift {ev:+.4f} stops")
    print(f"{len(y)} blocks, absolute error in stops: median {np.median(errors):.4f}, "
          f"90th percentile {np.percentile(errors, 90):.4f}")
    print("linear JPEG   measured scene   fitted scene")
    for idx in np.array_split(y.argsort(), 8):
        mid = np.median(y[idx])
        print(f"{mid:11.5f}   {np.median(measured[idx]):14.5f}   {scene(mid, *p[:2]):12.5f}")


def chart(im, corners):
    try:
        pts = np.array([float(v) for v in corners.split(",")]).reshape(4, 2)
    except ValueError:
        raise ValueError("expected four patch centres as x0,y0,x1,y1,x2,y2,x3,y3")
    if not np.all((pts >= 0) & (pts < im.shape[1::-1])):
        raise ValueError("chart centres must be inside the photo")
    edges = np.roll(pts, -1, axis=0) - pts
    if not np.all(np.linalg.det(np.stack([edges, np.roll(edges, -1, axis=0)], 1)) > 0):
        raise ValueError("chart centres must form a clockwise quadrilateral inside the photo")
    # Solve the projective map from patch coordinates to image pixels.
    uv = np.array([[0, 0, 1], [5, 0, 1], [5, 3, 1], [0, 3, 1]])
    rows = np.kron(uv, np.eye(2))
    matrix = np.c_[rows, -pts.reshape(-1, 1) * uv.repeat(2, axis=0)[:, :2]]
    coeff = np.linalg.solve(matrix, pts.ravel())
    transform = np.vstack([coeff[:6].reshape(3, 2).T, np.r_[coeff[6:], 1]])
    centres = np.mgrid[:4, :6][::-1].reshape(2, 24, 1)
    grid = centres + np.mgrid[-.2:.2:11j, -.2:.2:11j].reshape(2, 1, -1)
    xy = transform[:, :2] @ grid.reshape(2, -1) + transform[:, 2, None]
    if xy[2].min() <= 0:
        raise ValueError("invalid chart perspective")
    x, y = np.rint(xy[:2] / xy[2]).astype(int)
    if (x.min() < 0 or y.min() < 0 or x.max() >= im.shape[1] or y.max() >= im.shape[0]):
        raise ValueError("chart samples fall outside the photo")
    return np.median(linear(im[y, x]).reshape(24, -1, 3), axis=1)


def lab(rgb):
    xyz = (rgb @ XYZ.T) / XYZ.sum(1)
    x, y, z = np.where(xyz > (6/29)**3, np.cbrt(xyz), xyz*(841/108) + 4/29).T
    return np.array([116*y-16, 500*(x-y), 200*(y-z)]).T


def delta_e(a, b):
    l1, a1, b1 = a.T
    l2, a2, b2 = b.T
    chroma = (np.hypot(a1, b1) + np.hypot(a2, b2))/2
    g = 1 + .5*(1 - np.sqrt(chroma**7 / (chroma**7 + 25**7)))
    c1, c2 = np.hypot(g*a1, b1), np.hypot(g*a2, b2)
    h1, h2 = [np.degrees(np.arctan2(v, g*u)) % 360 for u, v in [(a1, b1), (a2, b2)]]
    achromatic = c1*c2 == 0
    dh = np.where(achromatic, 0, h2-h1)
    dh -= np.where(abs(dh) > 180, 360*np.sign(dh), 0)
    h = np.where(achromatic, h1+h2, (h1 + dh/2) % 360)
    c, l = (c1+c2)/2, (l1+l2)/2 - 50
    cos = lambda x: np.cos(np.radians(x))
    t = 1 - .17*cos(h-30) + .24*cos(2*h) + .32*cos(3*h+6) - .20*cos(4*h-63)
    rt = -2*np.sqrt(c**7/(c**7 + 25**7))*np.sin(np.radians(60*np.exp(-((h-275)/25)**2)))
    dl = (l2-l1)/(1 + .015*l*l/np.sqrt(20+l*l))
    dc = (c2-c1)/(1 + .045*c)
    dH = 2*np.sqrt(c1*c2)*np.sin(np.radians(dh/2))/(1 + .015*c*t)
    return np.sqrt(dl*dl + dc*dc + dH*dH + rt*dc*dH)


def compare(render, scan):
    neutral = np.array([render[18:] @ Y, scan[18:] @ Y])
    if neutral.min() <= 0:
        raise ValueError("black-clipped neutral patch")
    diff = np.log2(neutral[0]/neutral[1])
    ev = -np.median(diff)
    a, b = lab(render * 2**ev), lab(scan)
    l, u, v = np.stack([a[:18], b[:18]]).T
    sat = np.hypot(u, v) / np.maximum(l, 1e-8)
    ratio = sat[:, 0] / np.maximum(sat[:, 1], 1e-8)
    hue = np.degrees(np.arctan2(v, u))
    return ev, delta_e(a, b), diff+ev, ratio, (hue[:, 0]-hue[:, 1]+180)%360-180, (a-b)[18:, 1:]


def film(args):
    results = compare(chart(photo(args.render), args.chart_render), chart(photo(args.scan), args.chart_scan))
    ev, de, tone, ratio, hue, balance = results
    print(f"Render correction {ev:+.3f} stops. Differences are render minus scan.")
    print("patch            CIEDE2000    saturation ratio    hue shift")
    for i, name in enumerate(PATCHES):
        if i == 18:
            print("neutral          CIEDE2000   difference in stops")
        detail = f"{ratio[i]:18.3f}x {hue[i]:11.2f}°" if i < 18 else f"{tone[i-18]:+18.3f}"
        print(f"{name:16} {de[i]:8.2f} {detail}")
    print(f"Mean CIEDE2000 {de.mean():.2f}")
    spread = tone[:2].mean() - tone[-2:].mean()
    print("Contrast:", "reduce" if spread > .1 else "increase" if spread < -.1 else "close match")
    sat = np.median(ratio)
    print(f"Coupler strength (median C*/L* render/scan {sat:.2f}x):",
          "reduce" if sat > 1.05 else "increase" if sat < .95 else "close match")
    u, v = np.median(balance, axis=0)
    print(f"Print balance: neutral offsets a* {u:+.2f}, b* {v:+.2f}.",
          "Correct the cast before tuning individual hues." if np.hypot(u, v) > 1 else "Neutrals match.")


def selftest():
    rng = np.random.default_rng(42)
    pairs = []
    for ev in (.32, .81):
        x = gaussian_filter(rng.normal(size=(1024, 1536)), 34)
        x = np.exp2(np.clip(x / x.std()*1.7-3.5, -7, -.2))
        raw = np.repeat(np.rint(x*65535).astype("uint16")[:, :, None], 3, axis=2)
        odds = (x[48:-16, 72:-24]*2**ev/GREY)**1.72 * GREY/(1.09-GREY)
        y = 1.09 * odds/(1+odds)
        jpg = Image.fromarray(np.clip(255*(1.055*y**(1/2.4)-.055), 0, 255).round().astype("uint8"))
        buf = io.BytesIO()
        jpg.resize((720, 480)).convert("RGB").save(buf, "JPEG", quality=96)
        pairs.append(blocks(np.rot90(raw), photo(buf)))
    p = fit_curve(pairs)[0]
    np.testing.assert_allclose(p, [1.72, 1.09, .32, .81], atol=.03)
    with np.testing.assert_raises_regex(ValueError, "low correlation"):
        blocks(np.flip(raw, 0), photo(buf))
    rgb = rng.integers(20, 120, (4, 6, 3), dtype="uint16")
    rgb[3] = np.arange(120, 0, -20)[:, None]
    def sample(image):
        return chart(image.repeat(32, 0).repeat(32, 1), "16,16,176,16,176,112,16,112")
    scan = sample(rgb*256)
    np.testing.assert_allclose(scan, rgb.reshape(-1, 3)*256/65535)
    ev, de, tone, ratio, hue, _ = compare(scan, sample(rgb*512))
    np.testing.assert_allclose([ev, max(de), max(abs(tone)), max(abs(ratio-1)), max(abs(hue))],
                               [1, 0, 0, 0, 0], atol=1e-8)
    render = scan.copy()
    render[0], scan[0] = [.4, .1, .05], [.1, .3, .25]
    render[18] *= 2
    _, de, tone, ratio, hue, _ = compare(render, scan)
    np.testing.assert_allclose([de[0], tone[0], ratio[0], hue[0]], [42.5364, 1, 2.3243, -135.516], atol=.001)
    np.testing.assert_allclose(delta_e(np.array([50., 2.6772, -79.7751]), np.array([50., 0., -82.7485])),
                               2.0425, atol=.0001)
    print("selftest passed: camera curve, two RAW lifts, chart exposure, colour and CIEDE2000")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError(message)


def main():
    parser = Parser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    cam = commands.add_parser("camera")
    cam.add_argument("dng", nargs="?", type=Path)
    cam.add_argument("jpg", nargs="?", type=Path)
    cam.add_argument("--raw", nargs="+", action="append", type=Path, default=[], metavar="FILE",
                     help="repeat for each DNG and optional JPEG")
    cam.set_defaults(run=camera)
    film_cmd = commands.add_parser("film", description="Clockwise corner patch centres from dark skin, in pixels.")
    for side in ("render", "scan"):
        film_cmd.add_argument(side, type=Path)
        film_cmd.add_argument("--chart-" + side, required=True, metavar="x0,y0,x1,y1,x2,y2,x3,y3")
    film_cmd.set_defaults(run=film)
    commands.add_parser("selftest").set_defaults(run=lambda args: selftest())
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        sys.exit("error: " + " ".join(str(e).splitlines()))
