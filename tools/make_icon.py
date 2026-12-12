#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: make_icon.py
# Description: Renders logo.svg (circles only) into native/yaca.ico and optional still and animated previews with Pillow, so the executable icon always matches the vector logo.

"""Usage: python tools/make_icon.py [preview.png [orbit.gif]]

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
#@return list[dict] Circles in painting order with geometry, fill, stroke, dash lengths and initial gap.
#@error Raises KeyError for missing coordinates or ValueError for invalid numeric attributes.
def read_circles(text):
    circles = []
    for match in re.finditer(r"<circle\s([^>]*)/>", text):
        attributes = dict(re.findall(r'([\w-]+)="([^"]*)"', match.group(1)))
        scale = re.search(r"scale\(1 ([0-9.]+)\)", attributes.get("transform", ""))
        dash = [float(value) for value in attributes.get("stroke-dasharray", "").split()]
        circles.append({
            "id": attributes["id"], "offset": -float(attributes.get("stroke-dashoffset", "0")),
            "ratio": float(scale.group(1)) if scale else 1,
            "cx": float(attributes["cx"]), "cy": float(attributes["cy"]), "r": float(attributes["r"]),
            "fill": attributes.get("fill", "#000000"), "stroke": attributes.get("stroke"),
            "width": float(attributes.get("stroke-width", "0")), "dash": dash,
        })
    order = ("orbit", "planet", "eye", "pupil", "smile", "satellite", "moonEye", "moonPupil", "moonSmile")
    layers = {c["id"]: c for c in circles}
    return [layers[name] for name in order]


# Convert #rrggbb to an RGBA tuple.
#@param value str Hex color.
#@return tuple[int,int,int,int] Opaque RGBA color.
#@error Raises ValueError if a channel is not hexadecimal.
def color(value):
    return tuple(int(value[index:index + 2], 16) for index in (1, 3, 5)) + (255,)


# Rasterize a pose using the original circle centers, with enough room for a complete orbit.
#@param circles list[dict] Layers in compositing order.
#@param size int Edge in pixels.
#@param phase float|None Clockwise turns, or None for the tight static icon.
#@param blink float Fraction of eye closure from zero to one on the planet.
#@param wink float Fraction of eye closure on the satellite.
#@param glance float Gaze rotation in radians.
#@param mouth float Planet mouth opening from closed (zero) through the resting pose (one).
#@param companion float Satellite mouth opening.
#@return Image Anti-aliased RGBA image.
def render(circles, size, phase=None, blink=0, wink=0, glance=0, mouth=1, companion=1):
    big = size * SUPERSAMPLE
    scale = big / (304.0 if phase is not None else 256.0)
    image = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    angle = (phase or 0) * math.tau
    sx = circles[5]["cx"] - 128
    sy = circles[5]["cy"] - 128
    for index, layer in enumerate(circles):
        if index == 0 and size < 32:
            continue
        x, y, radius = layer["cx"], layer["cy"], layer["r"]
        ry, bend = radius, 0
        if index in (4, 8):
            opening = mouth if index == 4 else companion
            bend = max(0, 1 - opening)
            ry = radius * (layer["ratio"] * opening + 0.12 * bend)
        if index in (2, 3, 6, 7):
            eye = circles[6 if index >= 6 else 2]
            openness = 1 - (wink if index >= 6 else blink)
            if index in (3, 7):
                if openness < 0.16:
                    continue
                a = angle + glance
                dx, dy = x - eye["cx"], y - eye["cy"]
                x = eye["cx"] + dx * math.cos(a) - dy * math.sin(a)
                y = eye["cy"] + (dx * math.sin(a) + dy * math.cos(a)) * openness
            ry *= max(0.08, openness)
        if index >= 5:
            x += sx * math.cos(angle) - sy * math.sin(angle) - sx
            y += sx * math.sin(angle) + sy * math.cos(angle) - sy
        cx, cy = (x - 128) * scale + big / 2, (y - 128) * scale + big / 2
        r, rh = radius * scale, ry * scale
        if index == 0:
            on, off = layer["dash"]
            weight = max(layer["width"] * scale, SUPERSAMPLE * 0.7)
            edge = r + weight / 2
            for i in range(round(2 * math.pi * radius / (on + off))):
                start = math.degrees(i * (on + off) / radius)
                draw.arc((cx - edge, cy - edge, cx + edge, cy + edge), start,
                         start + math.degrees(on / radius), fill=color(layer["stroke"]), width=round(weight))
        elif bend:
            points = []
            for step in range(64):
                dx = r * math.cos(step * math.tau / 64)
                dy = rh * math.sin(step * math.tau / 64) + bend * (0.18 * r - 0.42 * dx * dx / r)
                points.append((cx + dx, cy + dy))
            draw.polygon(points, fill=color(layer["fill"]))
        else:
            ink = color(layer["fill"])
            draw.ellipse((cx - r, cy - rh, cx + r, cy + rh), fill=ink)
    return image.resize((size, size), Image.Resampling.LANCZOS)


# Preview the opening turn, two staggered blinks and the glance on the welcome page.
#@param circles list[dict] Parsed logo geometry.
#@param path str Output GIF path.
#@return None No return value.
#@effect Writes a white-backed animation with a pause at rest.
#@error Propagates image encoding or file errors.
def animation(circles, path):
    frames = []
    for index in range(104):
        u = min(1, index / 32)
        glance = -1.35 * math.sin(math.pi * min(1, max(0, index - 36) / 28)) ** 2
        blink = max(0, 1 - abs(index - 41) / 2)
        wink = max(0, 1 - abs(index - 49) / 2)
        elapsed = (index - 64) * 40
        mouth = 1 if elapsed < 0 else 1.48 * math.sin(math.pi * elapsed / 280) ** 2
        companion = 1 if elapsed < 0 else 0.4 + 0.6 * math.cos(math.pi * elapsed / 500) ** 2
        if index >= 99:
            mouth = (index - 99) / 4
            companion = 1
        mark = render(circles, 160, u * u * (3 - 2 * u), blink, wink, glance, mouth, companion)
        frame = Image.new("RGB", mark.size, "white")
        frame.paste(mark, mask=mark.getchannel("A"))
        frames.append(frame)
    frames[0].save(path, save_all=True, append_images=frames[1:], duration=[40] * 103 + [1250], loop=0)


# Write the icon file and an optional preview.
#@param none Reads sys.argv for the optional PNG and GIF paths.
#@return None No return value.
#@effect Writes native/yaca.ico and the requested previews when requested.
#@error Propagates SVG parsing and image file I/O failures.
def main():
    circles = read_circles(SVG.read_text(encoding="utf-8"))
    images = [render(circles, size) for size in SIZES]
    images[-1].save(ICO, format="ICO", sizes=[(size, size) for size in SIZES], append_images=images[:-1],
                    bitmap_format="bmp")
    if len(sys.argv) > 1:
        render(circles, 512).save(sys.argv[1])
    if len(sys.argv) > 2:
        animation(circles, sys.argv[2])
    print("wrote", ICO)


if __name__ == "__main__":
    main()
