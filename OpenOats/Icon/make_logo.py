#!/usr/bin/env python3
"""The BettrOats oat-leaf mark: three leaves (one up, two to the sides) as SVG.

Writes the Icon Composer layers (AppIcon.icon/Assets) and a flat preview. The same geometry is in
Sources/OpenOats/OatLeaves.swift (LEAVES below), so the app's drawings match the icon.
"""
import math, os, sys

# (base x, base y, tip x, tip y, half-width) in a unit box, y down.
LEAVES = {
    "top": (0.500, 0.600, 0.500, 0.000, 0.190),
    "left": (0.455, 0.985, 0.000, 0.580, 0.165),
    "right": (0.545, 0.985, 1.000, 0.580, 0.165),
}

def leaf_path(base_x, base_y, tip_x, tip_y, w, box, ox, oy):
    dx, dy = tip_x - base_x, tip_y - base_y
    length = math.hypot(dx, dy)
    nx, ny = -dy / length, dx / length
    def p(t, s):  # t along the axis, s across it (in half-widths)
        return (ox + (base_x + dx * t + nx * w * s) * box, oy + (base_y + dy * t + ny * w * s) * box)
    b, tip = p(0, 0), p(1, 0)
    c = [p(0.18, 1.25), p(0.70, 1.00), p(0.70, -1.00), p(0.18, -1.25)]
    f = lambda q: f"{q[0]:.2f},{q[1]:.2f}"
    return f"M{f(b)} C{f(c[0])} {f(c[1])} {f(tip)} C{f(c[2])} {f(c[3])} {f(b)} Z"

def svg(paths, fill="#FFFFFF", background=None, size=1024):
    bg = f'<rect width="{size}" height="{size}" rx="{size*0.225:.0f}" fill="{background}"/>' if background else ""
    body = "".join(f'<path d="{d}" fill="{fill}"/>' for d in paths)
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">{bg}{body}</svg>\n'

def main(out):
    box, ox, oy = 600, 212, 215  # the mark sits a little above centre, like a sprig
    d = {k: leaf_path(*v, box, ox, oy) for k, v in LEAVES.items()}
    assets = os.path.join(out, "AppIcon.icon", "Assets")
    os.makedirs(assets, exist_ok=True)
    open(os.path.join(assets, "leaf-top.svg"), "w").write(svg([d["top"]]))
    open(os.path.join(assets, "leaves-side.svg"), "w").write(svg([d["left"], d["right"]]))
    open(os.path.join(out, "preview.svg"), "w").write(svg(list(d.values()), "#FFFFFF", "#8FA584"))

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__)))
