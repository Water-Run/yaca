#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-10
# File: make_icon.py
# Description: Renders logo.svg (circles only) into native/yaca.ico and an optional PNG preview with Pillow, so the executable icon always matches the vector logo.

"""Usage: python tools/make_icon.py [preview.png]

Development tool only; needs Pillow. The logo uses nothing but <circle>
elements, so a tiny reader is enough and no SVG renderer is required.
"""

import math
import pathlib
import re
import sys

from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parents[1]
SVG = ROOT / "logo.svg"
ICO = ROOT / "native" / "yaca.ico"
# BMP-encoded entries only: Windows XP cannot read PNG-compressed icon images.
SIZES = [16, 24, 32, 48, 64, 128]
SUPERSAMPLE = 8


# Read every circle element with its attributes from the logo.
#@param text str SVG source.
#@return list[dict] Circles in drawing order with cx, cy, r, fill, stroke, width and dash.
#@error Raises KeyError for missing coordinates or ValueError for invalid numeric attributes.
def read_circles(text):
    circles = []
    for match in re.finditer(r"<circle\s([^>]*)/>", text):
        attributes = dict(re.findall(r'([\w-]+)="([^"]*)"', match.group(1)))
        dash = [float(value) for value in attributes.get("stroke-dasharray", "").split()]
        circles.append({
            "cx": float(attributes["cx"]), "cy": float(attributes["cy"]), "r": float(attributes["r"]),
            "fill": attributes.get("fill", "#000000"), "stroke": attributes.get("stroke"),
            "width": float(attributes.get("stroke-width", "0")), "dash": dash,
        })
    return circles


# Convert #rrggbb to an RGBA tuple.
#@param value str Hex color.
#@return tuple[int,int,int,int] Opaque RGBA color.
#@error Raises ValueError if a channel is not hexadecimal.
def color(value):
    return tuple(int(value[index:index + 2], 16) for index in (1, 3, 5)) + (255,)


# Draw the logo at one size.
#@param circles list[dict] Circles from read_circles.
#@param size int Output edge length in pixels.
#@return Image Anti-aliased RGBA image.
def render(circles, size):
    big = size * SUPERSAMPLE
    scale = big / 256.0
    image = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    for circle in circles:
        cx, cy, r = circle["cx"] * scale, circle["cy"] * scale, circle["r"] * scale
        box = [cx - r, cy - r, cx + r, cy + r]
        if circle["fill"] != "none":
            draw.ellipse(box, fill=color(circle["fill"]))
        if circle["stroke"] and size >= 32:
            # The dashed orbit becomes noise below 32 px, so small icons leave it out.
            width = max(1, round(circle["width"] * scale * (1.6 if size <= 48 else 1.0)))
            if circle["dash"]:
                on, off = circle["dash"][0], circle["dash"][1]
                circumference = 2 * math.pi * circle["r"]
                count = max(1, round(circumference / (on + off)))
                step = 360.0 / count
                sweep = step * on / (on + off)
                for index in range(count):
                    start = -90 + index * step
                    draw.arc(box, start, start + sweep, fill=color(circle["stroke"]), width=width)
            else:
                draw.ellipse(box, outline=color(circle["stroke"]), width=width)
    return image.resize((size, size), Image.LANCZOS)


# Write the icon file and an optional preview.
#@param none Reads sys.argv for the optional preview path.
#@return None No return value.
#@effect Writes native/yaca.ico and the preview PNG when requested.
#@error Propagates SVG parsing and image file I/O failures.
def main():
    circles = read_circles(SVG.read_text(encoding="utf-8"))
    images = [render(circles, size) for size in SIZES]
    images[-1].save(ICO, format="ICO", sizes=[(size, size) for size in SIZES], append_images=images[:-1],
                    bitmap_format="bmp")
    if len(sys.argv) > 1:
        render(circles, 512).save(sys.argv[1])
    print("wrote", ICO)


if __name__ == "__main__":
    main()
