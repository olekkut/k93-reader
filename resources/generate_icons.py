#!/usr/bin/env python3
"""
Generate crisp vector-drawn, 4x supersampled RGB PNG app icons for K93Reader:
  - resources/Icon-76.png    (76x76, iPad non-Retina / iPad 2)
  - resources/Icon-76@2x.png (152x152, iPad Retina)
  - resources/Icon-60@2x.png (120x120, iPhone Retina)

Zero third-party dependencies (standard library math, struct, zlib only).
"""

import math
import os
import struct
import zlib


def clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def smoothstep(edge0, edge1, x):
    t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def lerp(a, b, t):
    return a + (b - a) * t


def blend(bg, fg, alpha):
    a = clamp(alpha, 0.0, 1.0)
    return (
        bg[0] * (1.0 - a) + fg[0] * a,
        bg[1] * (1.0 - a) + fg[1] * a,
        bg[2] * (1.0 - a) + fg[2] * a,
    )


def sdf_rounded_box(px, py, cx, cy, hw, hh, r):
    qx = abs(px - cx) - hw + r
    qy = abs(py - cy) - hh + r
    outside = math.hypot(max(qx, 0.0), max(qy, 0.0))
    inside = min(max(qx, qy), 0.0)
    return outside + inside - r


def sample_icon(u, v):
    """
    Evaluate icon color in normalized coordinates u, v in [0, 1].
    Design: Deep archival slate-indigo gradient backdrop, warm paper open book
    with gently arched page tops, crisp ink text lines, and terracotta bookmark ribbon.
    """
    # Background: subtle warm-to-deep archival navy gradient + gentle radial highlight
    r_bg = lerp(30.0, 18.0, v)
    g_bg = lerp(46.0, 29.0, v)
    b_bg = lerp(68.0, 48.0, v)
    dist_center = math.hypot(u - 0.5, v - 0.42)
    glow = max(0.0, 1.0 - dist_center * 1.45) ** 2
    col = (r_bg + 26.0 * glow, g_bg + 34.0 * glow, b_bg + 42.0 * glow)

    # Subtle inner border frame
    frame_d = abs(sdf_rounded_box(u, v, 0.5, 0.5, 0.445, 0.445, 0.12)) - 0.005
    if frame_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, frame_d)
        col = blend(col, (145.0, 175.0, 205.0), a * 0.18)

    # Soft drop shadow under the open book
    sh_d = sdf_rounded_box(u, v, 0.5, 0.565, 0.365, 0.255, 0.05)
    if sh_d < 0.07:
        sh_a = (1.0 - smoothstep(-0.01, 0.065, sh_d)) * 0.42
        col = blend(col, (8.0, 12.0, 20.0), sh_a)

    # Book leather hardcover backing
    cover_d = sdf_rounded_box(u, v, 0.5, 0.535, 0.365, 0.255, 0.045)
    if cover_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, cover_d)
        cover_col = (
            lerp(64.0, 44.0, v),
            lerp(82.0, 58.0, v),
            lerp(106.0, 78.0, v),
        )
        col = blend(col, cover_col, a)

    # Page edge stack (warm aged paper underneath top sheets)
    stack_d = sdf_rounded_box(u, v, 0.5, 0.522, 0.335, 0.232, 0.028)
    if stack_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, stack_d)
        col = blend(col, (218.0, 208.0, 189.0), a)

    # Gently curved open book pages (left and right halves)
    dx = abs(u - 0.5)
    # Slight upward arch in the middle of each page, dipping into the center spine
    arch = 0.024 * math.sin(clamp(dx / 0.32, 0.0, 1.0) * math.pi)
    spine_dip = 0.018 * math.exp(-((dx / 0.055) ** 2))
    v_top = 0.295 - arch + spine_dip
    v_bot = 0.725 - arch * 0.6 + spine_dip * 0.9

    in_page_x = 0.315 - dx
    in_page_y = min(v - v_top, v_bot - v)
    page_d = -min(in_page_x, in_page_y)

    if page_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, page_d)
        # Paper color with subtle gutter shadow near center spine
        gutter = math.exp(-((dx / 0.052) ** 2))
        paper_base = (252.0, 247.0, 236.0)
        paper_gutter = (205.0, 195.0, 178.0)
        paper = (
            lerp(paper_base[0], paper_gutter[0], gutter * 0.75),
            lerp(paper_base[1], paper_gutter[1], gutter * 0.75),
            lerp(paper_base[2], paper_gutter[2], gutter * 0.75),
        )
        # Slight warm gradient from top-left to bottom-right
        tint = (u - 0.5) * 8.0 + (v - 0.5) * 10.0
        paper = (
            clamp(paper[0] - tint * 0.4, 0.0, 255.0),
            clamp(paper[1] - tint * 0.5, 0.0, 255.0),
            clamp(paper[2] - tint * 0.7, 0.0, 255.0),
        )
        col = blend(col, paper, a)

        # Crisp center crease line
        crease_d = dx - 0.0045
        if crease_d < 0.008:
            ca = (1.0 - smoothstep(-0.002, 0.004, crease_d)) * a * 0.45
            col = blend(col, (120.0, 110.0, 96.0), ca)

        # Left page typographic lines (clean editorial bars)
        if u < 0.475 and u > 0.22:
            # Chapter header bar (short accented)
            ly0 = 0.365 - arch * 0.85
            if abs(v - ly0) < 0.016 and u >= 0.245 and u <= 0.385:
                d_bar = sdf_rounded_box(u, v, 0.315, ly0, 0.070, 0.010, 0.005)
                ba = (1.0 - smoothstep(-0.002, 0.003, d_bar)) * a
                col = blend(col, (48.0, 68.0, 94.0), ba * 0.90)

            # Body text lines
            line_widths = [0.200, 0.195, 0.200, 0.180, 0.200, 0.150]
            for idx, lw in enumerate(line_widths):
                ly = 0.425 + idx * 0.044 - arch * 0.78
                cx = 0.245 + lw * 0.5
                d_bar = sdf_rounded_box(u, v, cx, ly, lw * 0.5, 0.0075, 0.004)
                if d_bar < 0.008:
                    ba = (1.0 - smoothstep(-0.002, 0.003, d_bar)) * a
                    col = blend(col, (92.0, 102.0, 114.0), ba * 0.78)

        # Right page typographic lines + subtle figure block
        if u > 0.525 and u < 0.78:
            # Upper illustration / drop-cap block
            fig_y = 0.425 - arch * 0.82
            d_fig = sdf_rounded_box(u, v, 0.650, fig_y, 0.095, 0.062, 0.012)
            if d_fig < 0.008:
                fa = (1.0 - smoothstep(-0.002, 0.003, d_fig)) * a
                col = blend(col, (226.0, 217.0, 200.0), fa)
                # Minimal geometric mountain/sun emblem inside illustration
                sun_d = math.hypot(u - 0.695, v - (fig_y - 0.022)) - 0.016
                if sun_d < 0.006:
                    sa = (1.0 - smoothstep(-0.002, 0.003, sun_d)) * fa
                    col = blend(col, (206.0, 96.0, 70.0), sa * 0.85)
                # Mountain triangle silhouette
                if v > fig_y - 0.01 and v < fig_y + 0.045:
                    m_h = (fig_y + 0.045) - v
                    m1 = abs(u - 0.625) - (0.055 - m_h * 0.95)
                    m2 = abs(u - 0.680) - (0.042 - m_h * 0.90)
                    md = min(m1, m2)
                    if md < 0.006:
                        ma = (1.0 - smoothstep(-0.002, 0.003, md)) * fa
                        col = blend(col, (64.0, 90.0, 118.0), ma * 0.85)

            # Lower body lines on right page
            r_widths = [0.195, 0.190, 0.195, 0.140]
            for idx, lw in enumerate(r_widths):
                ly = 0.535 + idx * 0.044 - arch * 0.75
                cx = 0.555 + lw * 0.5
                d_bar = sdf_rounded_box(u, v, cx, ly, lw * 0.5, 0.0075, 0.004)
                if d_bar < 0.008:
                    ba = (1.0 - smoothstep(-0.002, 0.003, d_bar)) * a
                    col = blend(col, (92.0, 102.0, 114.0), ba * 0.78)

    # Terracotta / vermilion bookmark ribbon emerging from top spine
    rib_cx = 0.562
    rib_hw = 0.030
    rib_top = 0.255
    rib_bot = 0.435
    # Swallowtail notch at bottom of ribbon
    notch_y = rib_bot - (rib_hw - abs(u - rib_cx)) * 0.82
    in_rib_x = rib_hw - abs(u - rib_cx)
    in_rib_y = min(v - rib_top, notch_y - v)
    rib_d = -min(in_rib_x, in_rib_y)
    if rib_d < 0.012:
        # Subtle shadow behind ribbon
        rsh_a = (1.0 - smoothstep(-0.002, 0.010, rib_d)) * 0.22
        col = blend(col, (20.0, 18.0, 18.0), rsh_a)
    if rib_d < 0.006:
        ra = 1.0 - smoothstep(-0.002, 0.003, rib_d)
        # Ribbon shading (highlight on left edge, deeper tone on right)
        shade = (u - (rib_cx - rib_hw)) / (2.0 * rib_hw)
        rib_col = (
            lerp(222.0, 182.0, shade),
            lerp(88.0, 60.0, shade),
            lerp(64.0, 46.0, shade),
        )
        col = blend(col, rib_col, ra)

    return col


def png_chunk(chunk_type, data):
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def render_png(size, out_path, ss=4):
    raw = bytearray()
    inv_size = 1.0 / size
    inv_ss = 1.0 / ss
    inv_ss2 = 1.0 / (ss * ss)
    offsets = [(i + 0.5) * inv_ss for i in range(ss)]

    for y in range(size):
        raw.append(0)  # filter type 0 (None)
        for x in range(size):
            sr = sg = sb = 0.0
            for oy in offsets:
                v = (y + oy) * inv_size
                for ox in offsets:
                    u = (x + ox) * inv_size
                    r, g, b = sample_icon(u, v)
                    sr += r
                    sg += g
                    sb += b
            raw.append(int(clamp(round(sr * inv_ss2), 0, 255)))
            raw.append(int(clamp(round(sg * inv_ss2), 0, 255)))
            raw.append(int(clamp(round(sb * inv_ss2), 0, 255)))

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)  # 8-bit RGB
    idat = zlib.compress(bytes(raw), level=9)
    png = b"\x89PNG\r\n\x1a\n"
    png += png_chunk(b"IHDR", ihdr)
    png += png_chunk(b"IDAT", idat)
    png += png_chunk(b"IEND", b"")

    with open(out_path, "wb") as f:
        f.write(png)
    print(f"Generated {out_path} ({size}x{size} RGB PNG, {len(png)} bytes)")


def main():
    out_dir = os.path.dirname(os.path.abspath(__file__))
    targets = [
        ("Icon-76.png", 76),
        ("Icon-76@2x.png", 152),
        ("Icon-60@2x.png", 120),
    ]
    for name, sz in targets:
        render_png(sz, os.path.join(out_dir, name), ss=4)


if __name__ == "__main__":
    main()
