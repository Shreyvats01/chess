#!/usr/bin/env python3
"""Draws the Hindsight launcher icons: a white ring that runs backwards
around a pawn ("looking back"), on tournament green. The same geometry as
paintHindsightGlyph in lib/ui/widgets/eval_widgets.dart. Original artwork.

    python3 tool/make_icons.py        # needs Pillow

Writes:
  android/app/src/main/res/mipmap-*/ic_launcher.png         legacy icons
  android/app/src/main/res/mipmap-*/ic_launcher_foreground.png
  android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml adaptive icon
  android/app/src/main/res/drawable/ic_launcher_background.xml
  ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png       (no alpha)
"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
GREEN = (0x0F, 0x4C, 0x3A, 255)
WHITE = (0xF4, 0xFA, 0xF7, 255)
SUPER = 4  # supersampling factor


def _quad(p0, c, p1, steps=24):
    """Points along a quadratic Bezier curve."""
    out = []
    for i in range(steps + 1):
        t = i / steps
        out.append((
            (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * c[0] + t ** 2 * p1[0],
            (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * c[1] + t ** 2 * p1[1],
        ))
    return out


def draw_mark(draw, s, cx, cy, color=WHITE):
    """The glyph for a mark of side s centred at (cx, cy)."""
    r = s * 0.29
    w = s * 0.06
    # The ring starts at -64.8 degrees and runs anticlockwise for 291.6
    # degrees, ending at 3.6 degrees. PIL draws clockwise, so draw 3.6 -> 295.2.
    start, end = 3.6, 295.2
    draw.arc([cx - r - w / 2, cy - r - w / 2, cx + r + w / 2, cy + r + w / 2], start, end, fill=color, width=round(w))
    x, y = cx + r * math.cos(math.radians(end)), cy + r * math.sin(math.radians(end))
    draw.ellipse([x - w / 2, y - w / 2, x + w / 2, y + w / 2], fill=color)  # round cap
    x, y = cx + r * math.cos(math.radians(start)), cy + r * math.sin(math.radians(start))
    d = s * 0.055
    draw.ellipse([x - d, y - d, x + d, y + d], fill=color)  # the dot at the end
    # Pawn.
    hr = s * 0.062
    hx, hy = cx, cy - s * 0.085
    draw.ellipse([hx - hr, hy - hr, hx + hr, hy + hr], fill=color)
    def pt(dx, dy):
        return (cx + s * dx, cy + s * dy)
    # The body starts where it meets the head, or a step shows at the neck.
    body = _quad(pt(0.04, -0.0382), pt(0.045, 0.06), pt(0.095, 0.115))
    body += [pt(-0.095, 0.115)]
    body += _quad(pt(-0.095, 0.115), pt(-0.045, 0.06), pt(-0.04, -0.0382))
    draw.polygon(body, fill=color)
    bw, bh = s * 0.22, s * 0.035
    by = cy + s * 0.13
    draw.rounded_rectangle([cx - bw / 2, by - bh / 2, cx + bw / 2, by + bh / 2], radius=s * 0.02, fill=color)


def full_icon(size, rounded):
    """Green square with the mark; rounded corners for Android legacy."""
    big = size * SUPER
    img = Image.new("RGBA", (big, big), GREEN)
    draw_mark(ImageDraw.Draw(img), big * 1.12, big / 2, big / 2)
    if rounded:
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, big - 1, big - 1], radius=big * 0.22, fill=255)
        img.putalpha(mask)
    return img.resize((size, size), Image.LANCZOS)


def foreground(size):
    """Adaptive icon foreground: the glyph only, inside the 66/108 safe zone."""
    big = size * SUPER
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw_mark(ImageDraw.Draw(img), big * 0.86, big / 2, big / 2)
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
        '    <solid android:color="#0F4C3A"/>\n'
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
