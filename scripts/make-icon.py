#!/usr/bin/env python3
"""Lento's app icon: an amber fermata (the musical 'hold') over a cream wave whose
cycles stretch wider from left to right, on warm charcoal.

Writes:
  Resources/AppIcon.icon   layered Icon Composer icon (SVG layers), compiled by
                           scripts/build-app.sh with actool so macOS 26+ shows it full-bleed
  Resources/AppIcon.png    1024 px flat render, used in the README
Needs Pillow (pip install pillow) for the PNG only.
"""
from __future__ import annotations

import json
import math
import pathlib
from dataclasses import dataclass

from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent
AMBER = "#D9A441"
CREAM = "#ECE6DC"
BG_TOP = (44, 38, 33)
BG_BOTTOM = (18, 16, 14)
Point = tuple[float, float]


@dataclass(frozen=True)
class Geometry:
    """Everything in units of the icon tile (0..1), so one design feeds SVG and PNG."""

    arc_center: Point = (0.5, 0.558)
    arc_radius: float = 0.328
    arc_thickness: float = 0.070
    dot_center: Point = (0.5, 0.504)
    dot_radius: float = 0.0485
    wave_x: tuple[float, float] = (0.109, 0.891)
    wave_y: float = 0.728
    wave_amp: float = 0.056
    wave_width: float = 0.0194


G = Geometry()


def fermata_outline(g: Geometry) -> tuple[list[Point], Point, Point, float, float]:
    """Engraved-style arc: thick at the crown, tapering to round ends.
    Returns the polygon plus the two end-cap centres and radii."""
    cx, cy = g.arc_center
    r, thick = g.arc_radius, g.arc_thickness
    end = thick * 0.16
    outer: list[Point] = []
    inner: list[Point] = []
    steps = 240
    for i in range(steps + 1):
        a = math.pi + math.pi * i / steps
        w = end + (thick - end) * math.sin(math.pi * i / steps) ** 1.4
        outer.append((cx + r * math.cos(a), cy + r * 0.92 * math.sin(a)))
        inner.append((cx + (r - w) * math.cos(a), cy + (r * 0.92 - w) * math.sin(a)))
    (lo, li), (ro, ri) = (outer[0], inner[0]), (outer[-1], inner[-1])
    left = ((lo[0] + li[0]) / 2, (lo[1] + li[1]) / 2)
    right = ((ro[0] + ri[0]) / 2, (ro[1] + ri[1]) / 2)
    return outer + inner[::-1], left, right, math.dist(lo, li) / 2, math.dist(ro, ri) / 2


def wave_points(g: Geometry, steps: int = 900) -> list[Point]:
    """A wave whose wavelength grows left to right (the music slowing down)."""
    x0, x1 = g.wave_x
    span = x1 - x0
    pts: list[Point] = []
    phase = 0.0
    for i in range(steps + 1):
        u = i / steps
        wavelength = span * (0.07 + 0.30 * u ** 1.6)
        phase += 2 * math.pi * (span / steps) / wavelength
        fade = math.sin(math.pi * u) ** 1.2
        pts.append((x0 + span * u, g.wave_y - g.wave_amp * fade * math.sin(phase)))
    return pts


def svg(size: int, body: str) -> str:
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" '
            f'viewBox="0 0 {size} {size}">\n{body}\n</svg>\n')


def fmt(points: list[Point], s: float) -> str:
    return " ".join(f"{x * s:.2f},{y * s:.2f}" for x, y in points)


def fermata_svg(size: int = 1024) -> str:
    poly, (lx, ly), (rx, ry), lr, rr = fermata_outline(G)
    dx, dy = G.dot_center
    s = size
    return svg(size, "\n".join([
        f'<polygon points="{fmt(poly, s)}" fill="{AMBER}"/>',
        f'<circle cx="{lx * s:.2f}" cy="{ly * s:.2f}" r="{lr * s:.2f}" fill="{AMBER}"/>',
        f'<circle cx="{rx * s:.2f}" cy="{ry * s:.2f}" r="{rr * s:.2f}" fill="{AMBER}"/>',
        f'<circle cx="{dx * s:.2f}" cy="{dy * s:.2f}" r="{G.dot_radius * s:.2f}" fill="{AMBER}"/>',
    ]))


def wave_svg(size: int = 1024) -> str:
    return svg(size, f'<polyline points="{fmt(wave_points(G), size)}" fill="none" stroke="{CREAM}" '
                     f'stroke-width="{G.wave_width * size:.2f}" stroke-linecap="round" stroke-linejoin="round"/>')


def layer_group(name: str, shadow: float, translucency: float) -> dict:
    return {
        "layers": [{"blend-mode": "normal", "image-name": f"{name}.svg", "name": name,
                    "position": {"scale": 1, "translation-in-points": [0, 0]}}],
        "name": name,
        "shadow": {"kind": "neutral", "opacity": shadow},
        "translucency": {"enabled": True, "value": translucency},
    }


def write_icon_bundle() -> None:
    bundle = ROOT / "Resources" / "AppIcon.icon"
    (bundle / "Assets").mkdir(parents=True, exist_ok=True)
    (bundle / "Assets" / "fermata.svg").write_text(fermata_svg())
    (bundle / "Assets" / "wave.svg").write_text(wave_svg())
    spec = {
        "fill": {"automatic-gradient": "extended-srgb:0.14118,0.12549,0.10980,1.00000"},
        "groups": [layer_group("fermata", 0.5, 0.2), layer_group("wave", 0.4, 0.3)],
        "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
    }
    (bundle / "icon.json").write_text(json.dumps(spec, indent=2) + "\n")


def squircle(size: int, inset: float, n: float = 5.0) -> list[Point]:
    half = size / 2 - inset
    c = size / 2
    out: list[Point] = []
    for i in range(720):
        t = 2 * math.pi * i / 720
        ct, st = math.cos(t), math.sin(t)
        out.append((c + half * math.copysign(abs(ct) ** (2 / n), ct), c + half * math.copysign(abs(st) ** (2 / n), st)))
    return out


def write_png(size: int = 1024, ss: int = 4) -> None:
    """Flat preview: the tile at 824 px inside 1024, as macOS draws it."""
    big = size * ss
    inset = (size - 824) / 2 * ss
    body = 824 * ss
    tile = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(tile)
    for y in range(big):
        t = y / (big - 1)
        d.line([(0, y), (big, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(BG_TOP, BG_BOTTOM)))

    def at(p: Point) -> Point:
        return inset + p[0] * body, inset + p[1] * body

    poly, left, right, lr, rr = fermata_outline(G)
    d.polygon([at(p) for p in poly], fill=AMBER)
    for c, r in ((left, lr), (right, rr), (G.dot_center, G.dot_radius)):
        x, y = at(c)
        d.ellipse([x - r * body, y - r * body, x + r * body, y + r * body], fill=AMBER)
    rad = G.wave_width * body / 2
    for p in wave_points(G, steps=8000):
        x, y = at(p)
        d.ellipse([x - rad, y - rad, x + rad, y + rad], fill=CREAM)

    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).polygon(squircle(big, inset), fill=255)
    out = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    out.paste(tile, (0, 0), mask)
    out.resize((size, size), Image.LANCZOS).save(ROOT / "Resources" / "AppIcon.png")


def main() -> None:
    write_icon_bundle()
    write_png()
    print("wrote Resources/AppIcon.icon and Resources/AppIcon.png")


if __name__ == "__main__":
    main()
