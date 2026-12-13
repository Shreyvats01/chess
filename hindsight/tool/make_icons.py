#!/usr/bin/env python3
"""Draws the Hindsight launcher icons: a pawn inside an arrow that circles
back on itself ("looking back"), white on a violet gradient. The same mark
as HindsightMark in lib/ui/widgets/eval_widgets.dart. Original artwork.

    python3 tool/make_icons.py        # needs Pillow

Writes:
  android/app/src/main/res/mipmap-*/ic_launcher.png         legacy icons
  android/app/src/main/res/mipmap-*/ic_launcher_foreground.png
  android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml adaptive icon
  android/app/src/main/res/values/ic_launcher_background.xml
  ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png       (no alpha)
"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
TOP, BOTTOM = (0x8D, 0x7E, 0xF7), (0x51, 0x40, 0xC8)
WHITE = (255, 255, 255, 255)
SUPER = 4  # supersampling factor


def gradient(size):
    """Diagonal gradient, top-left to bottom-right."""
    small = Image.new("RGB", (256, 256))
    px = small.load()
    for y in range(256):
        for x in range(256):
            t = (x + y) / 510
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM))
    return small.resize((size, size), Image.BILINEAR)


def draw_mark(draw, s, cx, cy):
    """The glyph, for a mark of side s centred at (cx, cy)."""
    r = s * 0.31
    w = s * 0.075
    # Arc running anticlockwise from -63° through 279°: PIL draws clockwise,
    # so draw from the end angle (18°) to the start angle (297°).
    box = [cx - r, cy - r, cx + r, cy + r]
    draw.arc([box[0] - w / 2, box[1] - w / 2, box[2] + w / 2, box[3] + w / 2], 18, 297, fill=WHITE, width=round(w))
    for angle in (297,):  # round cap at the tail
        x, y = cx + r * math.cos(math.radians(angle)), cy + r * math.sin(math.radians(angle))
        draw.ellipse([x - w / 2, y - w / 2, x + w / 2, y + w / 2], fill=WHITE)
    tip_x, tip_y = cx + r * math.cos(math.radians(18)), cy + r * math.sin(math.radians(18))
    draw.polygon([
        (tip_x - s * 0.02, tip_y - s * 0.11),
        (tip_x + s * 0.11, tip_y + s * 0.01),
        (tip_x - s * 0.06, tip_y + s * 0.07),
    ], fill=WHITE)
    # Pawn.
    hr = s * 0.07
    hx, hy = cx, cy - s * 0.09
    draw.ellipse([hx - hr, hy - hr, hx + hr, hy + hr], fill=WHITE)
    draw.polygon([
        (cx - s * 0.05, cy - s * 0.02), (cx + s * 0.05, cy - s * 0.02),
        (cx + s * 0.10, cy + s * 0.13), (cx - s * 0.10, cy + s * 0.13),
    ], fill=WHITE)


def full_icon(size, rounded):
    """Gradient square with the mark; rounded corners for Android legacy."""
    big = size * SUPER
    img = gradient(big).convert("RGBA")
    draw_mark(ImageDraw.Draw(img), big, big / 2, big / 2)
    if rounded:
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, big - 1, big - 1], radius=big * 0.22, fill=255)
        img.putalpha(mask)
    return img.resize((size, size), Image.LANCZOS)


def foreground(size):
    """Adaptive icon foreground: the glyph only, inside the 66/108 safe zone."""
    big = size * SUPER
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw_mark(ImageDraw.Draw(img), big * 66 / 108 * 1.15, big / 2, big / 2)
    return img.resize((size, size), Image.LANCZOS)


def main():
    res = ROOT / "android" / "app" / "src" / "main" / "res"
    for density, scale in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2), ("xxhdpi", 3), ("xxxhdpi", 4)):
        out = res / f"mipmap-{density}"
        out.mkdir(parents=True, exist_ok=True)
        full_icon(round(48 * scale), rounded=True).save(out / "ic_launcher.png")
        foreground(round(108 * scale)).save(out / "ic_launcher_foreground.png")
    (res / "mipmap-anydpi-v26").mkdir(exist_ok=True)
    (res / "mipmap-anydpi-v26" / "ic_launcher.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '</adaptive-icon>\n'
    )
    (res / "drawable" / "ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">\n'
        '    <gradient android:angle="315" android:startColor="#8D7EF7" android:endColor="#5140C8"/>\n'
        '</shape>\n'
    )

    appicon = ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    contents = json.loads((appicon / "Contents.json").read_text())
    done = set()
    for image in contents["images"]:
        name = image["filename"]
        if name in done:
            continue
        done.add(name)
        points = float(image["size"].split("x")[0])
        px = round(points * int(image["scale"].rstrip("x")))
        # The App Store rejects icons with an alpha channel; iOS rounds the corners.
        full_icon(px, rounded=False).convert("RGB").save(appicon / name)
    print(f"wrote Android mipmaps and {len(done)} iOS icons")


if __name__ == "__main__":
    main()
