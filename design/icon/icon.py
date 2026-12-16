#!/usr/bin/env python3
"""Window Strip app icon: three turned cards beside two stacked windows, on a dark macOS tile.

Writes the SVG masters next to this file and, with --icns, renders Resources/AppIcon.icns
(needs `pip install cairosvg` and macOS's iconutil). The menu bar glyph is drawn in code
(MenuBarIcon in Sources/main.swift) from the same small cut.
"""
import math, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DX, DY = 6, -3                                   # optical centring of the whole symbol (256 grid)
CARDS = [(18, 52 + i * 56, 58, 46, 9, 7) for i in range(3)]   # x, y, w, h, shrink, radius
BACK = (114, 50, 120, 102, 15)                   # x, y, w, h, radius
FRONT = (92, 96, 120, 112, 15)
GAP = 8                                          # gap around the front window
BAR = (16, 24, 6)                                # title bar: inset, distance from top, height
SMALL_CARDS = [(14, 46 + i * 62, 70, 52, 11, 8) for i in range(3)]   # 16 and 32 px cut
SMALL_FRONT = (104, 62, 136, 132, 18)
TILE = dict(stops=[("0", "#3A3F4D"), ("1", "#16181F")], card="#8E97AB", back="#C3CAD8", front="#FFFFFF")

def sh(x, y): return x + DX, y + DY

def rpoly(pts, radii):
    """Closed polygon with each corner rounded by its radius."""
    d = []
    for i, p1 in enumerate(pts):
        p0, p2 = pts[i - 1], pts[(i + 1) % len(pts)]
        def toward(a, b, t):
            k = min(t, math.dist(a, b) / 2) / math.dist(a, b)
            return a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k
        a, b = toward(p1, p0, radii[i]), toward(p1, p2, radii[i])
        d.append(f"{'M' if i == 0 else 'L'}{a[0]:.2f} {a[1]:.2f} Q{p1[0]:.2f} {p1[1]:.2f} {b[0]:.2f} {b[1]:.2f}")
    return " ".join(d) + " Z"

def rect(x, y, w, h, r): return rpoly([(x, y), (x + w, y), (x + w, y + h), (x, y + h)], [r] * 4)

def cards(spec):
    """Cards turned back about their left edge: the right edge is shorter top and bottom."""
    out = []
    for x, y, w, h, s, r in spec:
        x, y = sh(x, y)
        out.append(rpoly([(x, y), (x + w, y + s), (x + w, y + h - s), (x, y + h)], [r] * 4))
    return out

def front():
    x, y, w, h, r = FRONT; x, y = sh(x, y)
    return rect(x, y, w, h, r)

def title_bar():
    x, y, w, h, r = FRONT; x, y = sh(x, y); i, top, bh = BAR
    return rect(x + i, y + top, w - 2 * i, bh, bh / 2)

def back_cut():
    """The back window minus the front window and its gap: the part that shows."""
    bx, by, bw, bh, br = BACK; fx, fy, fw, fh, fr = FRONT
    gx, gy = fx + fw + GAP, fy - GAP
    pts = [sh(*p) for p in [(bx, by), (bx + bw, by), (bx + bw, by + bh), (gx, by + bh), (gx, gy), (bx, gy)]]
    return rpoly(pts, [br, br, 6, 4, fr + GAP, 4])

def small_front():
    x, y, w, h, r = SMALL_FRONT; x, y = sh(x, y)
    return rect(x, y, w, h, r)

def mark(small=False):
    """One-colour master: real holes for the gap and the title bar."""
    if small:
        body = "".join(f'<path d="{p}"/>' for p in cards(SMALL_CARDS) + [small_front()])
    else:
        body = "".join(f'<path d="{p}"/>' for p in cards(CARDS) + [back_cut()])
        body += f'<path fill-rule="evenodd" d="{front()} {title_bar()}"/>'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><g fill="#000">{body}</g></svg>\n'

def app_icon(small=False):
    """macOS grid: 1024 canvas, 824 tile at 100 with a 22.5 % radius and a soft shadow; symbol at 72 %."""
    t = TILE
    stops = "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in t["stops"])
    if small:
        layers = [(p, t["card"]) for p in cards(SMALL_CARDS)] + [(small_front(), t["front"])]
    else:
        layers = ([(p, t["card"]) for p in cards(CARDS)] + [(back_cut(), t["back"]), (front(), t["front"]),
                                                            (title_bar(), "url(#tile)")])
    inner = "".join(f'<path d="{p}" fill="{c}"/>' for p, c in layers)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<defs>
<linearGradient id="tile" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="256" y2="256">{stops}</linearGradient>
<filter id="shadow" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="14"/></filter>
</defs>
<rect x="100" y="112" width="824" height="824" rx="185.4" fill="#000" fill-opacity="0.28" filter="url(#shadow)"/>
<g transform="translate(100 100) scale({824 / 256})">
<rect width="256" height="256" rx="57.6" fill="url(#tile)"/>
<g transform="translate(35.84 35.84) scale(0.72)">{inner}</g>
</g>
</svg>
'''

def write(name, text):
    with open(os.path.join(HERE, name), "w") as f: f.write(text)

def icns():
    import cairosvg
    out = os.path.join(HERE, "..", "..", "Resources", "AppIcon.icns")
    with tempfile.TemporaryDirectory() as tmp:
        iconset = os.path.join(tmp, "AppIcon.iconset"); os.mkdir(iconset)
        for base in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = base * scale
                src = "AppIcon-small.svg" if px <= 32 else "AppIcon.svg"
                name = f"icon_{base}x{base}{'@2x' if scale == 2 else ''}.png"
                cairosvg.svg2png(url=os.path.join(HERE, src), write_to=os.path.join(iconset, name),
                                 output_width=px, output_height=px)
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
    print("wrote", os.path.normpath(out))

write("mark.svg", mark())
write("mark-small.svg", mark(small=True))
write("AppIcon.svg", app_icon())
write("AppIcon-small.svg", app_icon(small=True))
if "--icns" in sys.argv: icns()
