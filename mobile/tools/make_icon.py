"""Generates the 1024x1024 app icon (liquid-glass tile + sideload arrow) with pure Python + zlib."""
import math
import os
import struct
import zlib

SIZE = 1024
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "HoshinoMobile", "Resources", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")


def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else hi if v > hi else v


def mix(a, b, t):
    return a + (b - a) * t


def smoothstep(e0, e1, x):
    t = clamp((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)


def sd_round_rect(px, py, cx, cy, hw, hh, r):
    qx = abs(px - cx) - (hw - r)
    qy = abs(py - cy) - (hh - r)
    return math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r


def render():
    rows = []
    for y in range(SIZE):
        row = bytearray()
        row.append(0)  # filter type 0
        for x in range(SIZE):
            # base vertical gradient
            t = y / (SIZE - 1)
            r = mix(0x0B, 0x16, t)
            g = mix(0x10, 0x1C, t)
            b = mix(0x22, 0x3A, t)

            # glows
            d1 = math.hypot(x - 360, y - 300) / 520.0
            k1 = max(0.0, 1.0 - d1) ** 2 * 0.55
            r, g, b = mix(r, 0x6C, k1), mix(g, 0x8C, k1), mix(b, 0xFF, k1)
            d2 = math.hypot(x - 720, y - 240) / 460.0
            k2 = max(0.0, 1.0 - d2) ** 2 * 0.5
            r, g, b = mix(r, 0xA7, k2), mix(g, 0x8B, k2), mix(b, 0xFA, k2)
            d3 = math.hypot(x - 520, y - 860) / 460.0
            k3 = max(0.0, 1.0 - d3) ** 2 * 0.28
            r, g, b = mix(r, 0x2F, k3), mix(g, 0xD6, k3), mix(b, 0xA8, k3)

            # glass tile
            d = sd_round_rect(x, y, 512, 512, 250, 250, 132)
            alpha = 1.0 - smoothstep(-1.5, 1.5, d)
            if alpha > 0:
                tt = clamp((x - 262) / 500.0 * 0.5 + (y - 262) / 500.0 * 0.5)
                tr, tg, tb = mix(0x7E, 0x5A, tt), mix(0x9A, 0x74, tt), mix(0xFF, 0xE8, tt)
                # glass sheen: brighter near top
                sheen = clamp(1.0 - (y - 262) / 420.0) * 0.22
                tr, tg, tb = mix(tr, 255, sheen), mix(tg, 255, sheen), mix(tb, 255, sheen)
                r, g, b = mix(r, tr, alpha * 0.96), mix(g, tg, alpha * 0.96), mix(b, tb, alpha * 0.96)
                # specular border
                ring = 1.0 - smoothstep(0.0, 7.0, abs(d + 3.5))
                if ring > 0:
                    r, g, b = mix(r, 255, ring * 0.75), mix(g, 255, ring * 0.75), mix(b, 255, ring * 0.75)

            # sideload arrow (white): shaft + head, softly anti-aliased
            def cov(sd):
                return 1.0 - smoothstep(-1.2, 1.2, sd)

            shaft = sd_round_rect(x, y, 512, 452, 38, 108, 22)
            a1 = cov(shaft)
            # arrow head: triangle pointing down, apex (512, 712), top edge y=548, half width 150
            if 548 <= y <= 712:
                hw = 150 * (712 - y) / 164.0
                sd_tri = abs(x - 512) - hw
                a2 = 1.0 - smoothstep(-1.2, 1.2, sd_tri)
            else:
                a2 = 0.0
            a = max(a1, a2)
            if a > 0:
                r, g, b = mix(r, 255, a), mix(g, 255, a), mix(b, 255, a)

            # rounded corners of the icon (iOS masks anyway, but keep it clean)
            dc = sd_round_rect(x, y, 512, 512, 512, 512, 0)
            ca = 1.0 - smoothstep(-1.0, 1.0, dc)
            r, g, b = mix(0, r, ca), mix(0, g, ca), mix(0, b, ca)
            row += bytes((int(clamp(r, 0, 255)), int(clamp(g, 0, 255)), int(clamp(b, 0, 255)), 255))
        rows.append(bytes(row))
    return b"".join(rows)


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def main():
    raw = render()
    ihdr = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "wb") as f:
        f.write(png)
    print("wrote", os.path.abspath(OUT), len(png), "bytes")


if __name__ == "__main__":
    main()
