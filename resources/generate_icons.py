#!/usr/bin/env python3
"""
Generate crisp vector-drawn, 4x supersampled RGB PNG app icons for K93Reader:
  - resources/Icon-76.png    (76x76, iPad non-Retina / iPad 2)
  - resources/Icon-76@2x.png (152x152, iPad Retina)
  - resources/Icon-60@2x.png (120x120, iPhone Retina)

Design (v0.8.0): Refined minimal editorial open-book + warm-paper / slate-accent
geometric icon, matching the vector emblem rendered in K93DiagnosticsViewController.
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
    Refined minimal editorial open-book on matte archival slate backdrop with
    warm archival paper pages, crisp center spine crease, clean typographic bars,
    and a terracotta bookmark ribbon.
    """
    # Matte archival slate gradient (matches K93DiagnosticsViewController emblem)
    r_bg = lerp(37.0, 24.0, v)
    g_bg = lerp(58.0, 39.0, v)
    b_bg = lerp(79.0, 56.0, v)
    dist_center = math.hypot(u - 0.5, v - 0.44)
    lift = max(0.0, 1.0 - dist_center * 1.4) ** 2
    col = (r_bg + 12.0 * lift, g_bg + 16.0 * lift, b_bg + 20.0 * lift)

    # Crisp editorial inset hairline frame
    frame_d = abs(sdf_rounded_box(u, v, 0.5, 0.5, 0.425, 0.425, 0.085)) - 0.0055
    if frame_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, frame_d)
        col = blend(col, (178.0, 202.0, 224.0), a * 0.24)

    # Hardcover slate-blue backing slab (flat, crisp)
    cover_d = sdf_rounded_box(u, v, 0.5, 0.538, 0.355, 0.232, 0.042)
    if cover_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, cover_d)
        cover_col = (
            lerp(56.0, 44.0, v),
            lerp(78.0, 62.0, v),
            lerp(102.0, 84.0, v),
        )
        col = blend(col, cover_col, a)

    # Warm archival page edge block beneath open sheets
    stack_d = sdf_rounded_box(u, v, 0.5, 0.514, 0.325, 0.224, 0.028)
    if stack_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, stack_d)
        col = blend(col, (221.0, 211.0, 192.0), a)

    # Gently arched left & right open book pages
    dx = abs(u - 0.5)
    arch = 0.022 * math.sin(clamp(dx / 0.305, 0.0, 1.0) * math.pi)
    spine_dip = 0.032 * math.exp(-((dx / 0.065) ** 2))
    v_top = 0.278 - arch + spine_dip
    v_bot = 0.706 - arch * 0.55 + spine_dip * 0.75

    in_page_x = 0.305 - dx
    in_page_y = min(v - v_top, v_bot - v)
    page_d = -min(in_page_x, in_page_y)

    if page_d < 0.01:
        a = 1.0 - smoothstep(-0.003, 0.004, page_d)
        gutter = math.exp(-((dx / 0.055) ** 2))
        if u < 0.5:
            paper_base = (249.0, 244.0, 233.0)
        else:
            paper_base = (241.0, 234.0, 220.0)
        paper_gutter = (206.0, 196.0, 179.0)
        paper = (
            lerp(paper_base[0], paper_gutter[0], gutter * 0.55),
            lerp(paper_base[1], paper_gutter[1], gutter * 0.55),
            lerp(paper_base[2], paper_gutter[2], gutter * 0.55),
        )
        col = blend(col, paper, a)

        # Crisp center spine crease
        crease_d = dx - 0.006
        if crease_d < 0.008:
            ca = (1.0 - smoothstep(-0.002, 0.004, crease_d)) * a * 0.58
            col = blend(col, (122.0, 112.0, 98.0), ca)

        # Left page minimal editorial typographic bars
        if 0.225 < u < 0.470:
            # Chapter title bar (slate accent)
            ly0 = 0.365 - arch * 0.75
            d_hdr = sdf_rounded_box(u, v, 0.318, ly0, 0.072, 0.013, 0.005)
            if d_hdr < 0.008:
                ba = (1.0 - smoothstep(-0.002, 0.003, d_hdr)) * a
                col = blend(col, (44.0, 68.0, 94.0), ba * 0.92)

            # 4 crisp body text bars
            l_widths = [0.195, 0.190, 0.195, 0.140]
            for idx, lw in enumerate(l_widths):
                ly = 0.438 + idx * 0.056 - arch * 0.65
                cx = 0.246 + lw * 0.5
                d_bar = sdf_rounded_box(u, v, cx, ly, lw * 0.5, 0.011, 0.004)
                if d_bar < 0.008:
                    ba = (1.0 - smoothstep(-0.002, 0.003, d_bar)) * a
                    col = blend(col, (98.0, 108.0, 120.0), ba * 0.78)

        # Right page minimal editorial typographic bars (below ribbon)
        if 0.530 < u < 0.775:
            r_widths = [0.190, 0.190, 0.185, 0.132]
            for idx, lw in enumerate(r_widths):
                ly = 0.438 + idx * 0.056 - arch * 0.65
                cx = 0.560 + lw * 0.5
                d_bar = sdf_rounded_box(u, v, cx, ly, lw * 0.5, 0.011, 0.004)
                if d_bar < 0.008:
                    ba = (1.0 - smoothstep(-0.002, 0.003, d_bar)) * a
                    col = blend(col, (98.0, 108.0, 120.0), ba * 0.78)

    # Terracotta geometric bookmark ribbon emerging cleanly from top spine
    rib_cx = 0.581
    rib_hw = 0.036
    rib_top = 0.235
    rib_bot = 0.415
    notch_y = rib_bot - (rib_hw - abs(u - rib_cx)) * 0.85
    in_rib_x = rib_hw - abs(u - rib_cx)
    in_rib_y = min(v - rib_top, notch_y - v)
    rib_d = -min(in_rib_x, in_rib_y)
    if rib_d < 0.008:
        ra = 1.0 - smoothstep(-0.002, 0.003, rib_d)
        shade = clamp((u - (rib_cx - rib_hw)) / (2.0 * rib_hw), 0.0, 1.0)
        rib_col = (
            lerp(214.0, 186.0, shade),
            lerp(94.0, 72.0, shade),
            lerp(66.0, 50.0, shade),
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
