"""Generate halo-free 8-bit grayscale BMFont icon atlas for Garmin_HRM_4x4.

Uses 8-bit grayscale white-on-black (`mode="L"`, `alphaChnl=1`) and integer 16x16 box
downsampling (`.reduce(16)`) for crisp, zero-halo icons on Forerunner 965 AMOLED.
"""
import math
import os
import re
from pathlib import Path
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / "resources" / "fonts"


def _arc_pts(x1, y1, rx, ry, phi_deg, fa, fs, x2, y2, steps=48):
    if abs(x1 - x2) < 1e-6 and abs(y1 - y2) < 1e-6:
        return []
    rx, ry = abs(rx), abs(ry)
    if rx < 1e-6 or ry < 1e-6:
        return [(x2, y2)]
    phi = math.radians(phi_deg)
    cp, sp = math.cos(phi), math.sin(phi)
    dx2, dy2 = (x1 - x2) / 2.0, (y1 - y2) / 2.0
    x1p = cp * dx2 + sp * dy2
    y1p = -sp * dx2 + cp * dy2
    lam = (x1p**2) / (rx**2) + (y1p**2) / (ry**2)
    if lam > 1.0:
        s = math.sqrt(lam)
        rx *= s
        ry *= s
    num = max(0.0, rx**2 * ry**2 - rx**2 * y1p**2 - ry**2 * x1p**2)
    den = rx**2 * y1p**2 + ry**2 * x1p**2
    sq = math.sqrt(num / den) if den > 1e-9 else 0.0
    if bool(fa) == bool(fs):
        sq = -sq
    cxp = sq * rx * y1p / ry
    cyp = -sq * ry * x1p / rx
    cx = cp * cxp - sp * cyp + (x1 + x2) / 2.0
    cy = sp * cxp + cp * cyp + (y1 + y2) / 2.0

    def vang(ux, uy, vx, vy):
        return math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)

    ux, uy = (x1p - cxp) / rx, (y1p - cyp) / ry
    vx, vy = (-x1p - cxp) / rx, (-y1p - cyp) / ry
    t1 = vang(1.0, 0.0, ux, uy)
    dt = vang(ux, uy, vx, vy)
    if not fs and dt > 0:
        dt -= 2 * math.pi
    elif fs and dt < 0:
        dt += 2 * math.pi
    pts = []
    for i in range(1, steps + 1):
        t = t1 + dt * (i / steps)
        xr, yr = rx * math.cos(t), ry * math.sin(t)
        pts.append((cp * xr - sp * yr + cx, sp * xr + cp * yr + cy))
    return pts


def _parse_path(d: str):
    tokens = re.findall(r"[A-Za-z]|[-+]?(?:\d*\.\d+|\d+)", d)
    idx = 0
    subpaths = []
    cur = []
    cx = cy = sx = sy = 0.0
    cmd = None
    while idx < len(tokens):
        if tokens[idx].isalpha():
            cmd = tokens[idx]
            idx += 1
            if cmd in ("Z", "z"):
                if cur:
                    cur.append((sx, sy))
                    subpaths.append((cur, True))
                    cur = []
                cx, cy = sx, sy
                continue
        if cmd == "M":
            x, y = float(tokens[idx]), float(tokens[idx + 1]); idx += 2
            if cur: subpaths.append((cur, False))
            cx, cy = sx, sy = x, y; cur = [(cx, cy)]; cmd = "L"
        elif cmd == "m":
            x, y = cx + float(tokens[idx]), cy + float(tokens[idx + 1]); idx += 2
            if cur: subpaths.append((cur, False))
            cx, cy = sx, sy = x, y; cur = [(cx, cy)]; cmd = "l"
        elif cmd == "L":
            cx, cy = float(tokens[idx]), float(tokens[idx + 1]); idx += 2; cur.append((cx, cy))
        elif cmd == "l":
            cx += float(tokens[idx]); cy += float(tokens[idx + 1]); idx += 2; cur.append((cx, cy))
        elif cmd == "H":
            cx = float(tokens[idx]); idx += 1; cur.append((cx, cy))
        elif cmd == "h":
            cx += float(tokens[idx]); idx += 1; cur.append((cx, cy))
        elif cmd == "V":
            cy = float(tokens[idx]); idx += 1; cur.append((cx, cy))
        elif cmd == "v":
            cy += float(tokens[idx]); idx += 1; cur.append((cx, cy))
        elif cmd in ("A", "a"):
            rx, ry = float(tokens[idx]), float(tokens[idx + 1])
            rot = float(tokens[idx + 2])
            fa, fs = int(float(tokens[idx + 3])), int(float(tokens[idx + 4]))
            nx, ny = float(tokens[idx + 5]), float(tokens[idx + 6]); idx += 7
            if cmd == "a": nx += cx; ny += cy
            cur.extend(_arc_pts(cx, cy, rx, ry, rot, fa, fs, nx, ny))
            cx, cy = nx, ny
        elif cmd in ("C", "c"):
            x1, y1 = float(tokens[idx]), float(tokens[idx + 1])
            x2, y2 = float(tokens[idx + 2]), float(tokens[idx + 3])
            nx, ny = float(tokens[idx + 4]), float(tokens[idx + 5]); idx += 6
            if cmd == "c": x1 += cx; y1 += cy; x2 += cx; y2 += cy; nx += cx; ny += cy
            for s in range(1, 25):
                t = s / 24.0; mt = 1.0 - t
                cur.append((mt**3 * cx + 3 * mt**2 * t * x1 + 3 * mt * t**2 * x2 + t**3 * nx,
                            mt**3 * cy + 3 * mt**2 * t * y1 + 3 * mt * t**2 * y2 + t**3 * ny))
            cx, cy = nx, ny
        elif cmd in ("S", "s"):
            x2, y2 = float(tokens[idx]), float(tokens[idx + 1])
            nx, ny = float(tokens[idx + 2]), float(tokens[idx + 3]); idx += 4
            if cmd == "s": x2 += cx; y2 += cy; nx += cx; ny += cy
            x1, y1 = cx, cy
            for s in range(1, 25):
                t = s / 24.0; mt = 1.0 - t
                cur.append((mt**3 * cx + 3 * mt**2 * t * x1 + 3 * mt * t**2 * x2 + t**3 * nx,
                            mt**3 * cy + 3 * mt**2 * t * y1 + 3 * mt * t**2 * y2 + t**3 * ny))
            cx, cy = nx, ny
        else:
            raise ValueError(f"Unsupported SVG path command: {cmd}")
    if cur:
        subpaths.append((cur, False))
    return subpaths


def svg_icon(body: str, px: int, default_sw: float) -> Image.Image:
    S = 16
    W_hi = px * S
    scale = W_hi / 24.0
    im = Image.new("L", (W_hi, W_hi), 0)
    dr = ImageDraw.Draw(im)

    def stroke_poly(pts_24, sw_24, fill_closed=False):
        pts = [(x * scale, y * scale) for x, y in pts_24]
        if fill_closed and len(pts) >= 3:
            dr.polygon(pts, fill=255)
        if sw_24 <= 0:
            return
        r = (sw_24 * scale) / 2.0
        w_int = max(1, int(round(sw_24 * scale)))
        for i in range(len(pts) - 1):
            dr.line([pts[i], pts[i + 1]], fill=255, width=w_int)
        for x, y in pts:
            dr.ellipse([x - r, y - r, x + r, y + r], fill=255)

    for tag in re.finditer(r"<(circle|rect|path)\b([^>]*)/?>", body):
        kind, attrs = tag.group(1), tag.group(2)
        kv = dict(re.findall(r'(\w[\w-]*)="([^"]+)"', attrs))
        sw = float(kv.get("stroke-width", default_sw))
        is_filled = kv.get("fill") == "#fff"
        if kind == "circle":
            cx_v, cy_v, r_v = float(kv["cx"]) * scale, float(kv["cy"]) * scale, float(kv["r"]) * scale
            if is_filled:
                dr.ellipse([cx_v - r_v, cy_v - r_v, cx_v + r_v, cy_v + r_v], fill=255)
            else:
                ro = r_v + (sw * scale) / 2.0
                ri = max(0.0, r_v - (sw * scale) / 2.0)
                dr.ellipse([cx_v - ro, cy_v - ro, cx_v + ro, cy_v + ro], fill=255)
                if ri > 0:
                    dr.ellipse([cx_v - ri, cy_v - ri, cx_v + ri, cy_v + ri], fill=0)
        elif kind == "rect":
            x_v, y_v = float(kv["x"]) * scale, float(kv["y"]) * scale
            w_v, h_v = float(kv["width"]) * scale, float(kv["height"]) * scale
            rx_v = float(kv.get("rx", 0)) * scale
            if is_filled:
                dr.rounded_rectangle([x_v, y_v, x_v + w_v, y_v + h_v], radius=rx_v, fill=255)
            else:
                dr.rounded_rectangle([x_v, y_v, x_v + w_v, y_v + h_v], radius=rx_v, outline=255, width=int(round(sw * scale)))
        elif kind == "path":
            for pts_24, _ in _parse_path(kv["d"]):
                stroke_poly(pts_24, 0.0 if (is_filled and kv.get("stroke") == "none") else sw, fill_closed=is_filled)

    return im.reduce(S)


def pack(glyphs, pad=2, maxw=256):
    x = y = rowh = 0
    placed = []
    for g in glyphs:
        w, h = g["img"].size
        if x + w + pad > maxw:
            x = 0; y += rowh + pad; rowh = 0
        placed.append((x, y)); x += w + pad; rowh = max(rowh, h)
    H = y + rowh
    Hp = 8
    while Hp < H:
        Hp *= 2
    return placed, maxw, Hp


def write_fnt(name: str, px: int, icons: dict, sw: float):
    glyphs = [dict(id=ord(ch), img=svg_icon(body, px, sw), xo=0, yo=0, adv=px) for ch, body in icons.items()]
    placed, W, H = pack(glyphs)
    atlas = Image.new("L", (W, H), 0)
    lines = [
        f'info face="FourByFourIcons" size={px} bold=0 italic=0 charset="" unicode=1 stretchH=100 smooth=1 aa=1 padding=0,0,0,0 spacing=1,1 outline=0',
        f'common lineHeight={px} base={px} scaleW={W} scaleH={H} pages=1 packed=0 alphaChnl=1 redChnl=0 greenChnl=0 blueChnl=0',
        f'page id=0 file="{name}.png"',
        f'chars count={len(glyphs)}'
    ]
    for g, (gx, gy) in zip(glyphs, placed):
        a = g["img"]
        atlas.paste(a, (gx, gy))
        lines.append(f"char id={g['id']} x={gx} y={gy} width={a.size[0]} height={a.size[1]} xoffset={g['xo']} yoffset={g['yo']} xadvance={g['adv']} page=0 chnl=15")
    atlas.save(OUT / f"{name}.png")
    (OUT / f"{name}.fnt").write_text("\n".join(lines) + "\n", encoding="utf-8")


# 26x26 high-legibility 4x4 HRM glyphs:
#   C: Chest-Strap HRM 600 Pod
#   S: Satellite / GPS Lock Beacon
#   M: Mountain / Hill Climb
#   H: Heart
#   K: Checkmark
ICONS_26 = {
    'C': '<path d="M1.5 10.2h4.6M1.5 13.8h4.6M17.9 10.2h4.6M17.9 13.8h4.6" stroke-width="2.1"/><rect x="6.0" y="6.8" width="12.0" height="10.4" rx="3.8" stroke-width="2.1"/><path d="M8.7 12.2h1.7l1.1-2.3 1.4 4.4 1.1-2.1h1.3" stroke-width="1.8"/>',
    'S': '<circle cx="12" cy="12" r="3.0" fill="#fff" stroke="none"/><path d="M7.5 16.5a6.4 6.4 0 0 1 0-9.0M16.5 7.5a6.4 6.4 0 0 1 0 9.0M4.5 19.5a10.6 10.6 0 0 1 0-15.0M19.5 4.5a10.6 10.6 0 0 1 0 15.0" stroke-width="2.0"/>',
    'M': '<path d="M2.5 19.0L10.0 6.5L14.8 14.0L17.5 10.5L21.5 19.0Z" stroke-width="2.1"/>',
    'H': '<path d="M12 20.0s-7.5-4.5-7.5-10.0A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.7c0 5.5-7.5 10.0-7.5 10.0z"/>',
    'K': '<path d="M4.5 12.6l5.0 5.0 10.0-10.8" stroke-width="2.4"/>',
}


def main():
    os.makedirs(OUT, exist_ok=True)
    write_fnt("icons24", 26, ICONS_26, 2.15)
    xml = [
        "<fonts>",
        "    <!-- Text uses Garmin native vector fonts; only 8-bit grayscale icon glyphs are bundled. -->",
        '    <font id="F_icons24" filename="icons24.fnt" antialias="true" />',
        "</fonts>",
    ]
    (OUT / "fonts.xml").write_text("\n".join(xml) + "\n", encoding="utf-8")
    print("Generated halo-free 8-bit grayscale BMFont atlas: icons24 (26px).")


if __name__ == "__main__":
    main()
