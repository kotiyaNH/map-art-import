#!/usr/bin/env python3
"""1024 图标：奶油纸底 + 双根陶土橙线不规律游荡 + 地图块拼图。
全幅不透明方形（无自带圆角/透明边，系统套圆角不露底）。"""
import sys
from PIL import Image, ImageDraw, ImageFilter

S = 1024
img = Image.new("RGB", (S, S), (250, 249, 245))
d = ImageDraw.Draw(img)

# 地图块拼图（4x3，莫奈色像素块，居中留边不贴边）
palette = [(184, 201, 192), (168, 191, 168), (147, 178, 148),
           (127, 161, 132), (95, 114, 99), (74, 93, 79),
           (138, 155, 110), (119, 135, 92), (232, 176, 75)]
x0, y0, tw, th = 212, 300, 150, 150
for r in range(3):
    for c in range(4):
        for py in range(4):
            for px in range(4):
                idx = (c * 3 + r * 5 + px + py * 2) % len(palette)
                if r == 0 and c == 3 and px >= 2 and py <= 1:
                    idx = 8
                d.rectangle([x0 + c * tw + px * tw // 4,
                             y0 + r * th + py * th // 4,
                             x0 + c * tw + (px + 1) * tw // 4,
                             y0 + r * th + (py + 1) * th // 4],
                            fill=palette[idx])
for c in range(5):
    d.line([x0 + c * tw, y0, x0 + c * tw, y0 + 3 * th],
           fill=(250, 249, 245), width=6)
for r in range(4):
    d.line([x0, y0 + r * th, x0 + 4 * tw, y0 + r * th],
           fill=(250, 249, 245), width=6)


def bezier(p0, p1, p2, p3, steps=90):
    pts = []
    for i in range(steps + 1):
        t = i / steps
        mt = 1 - t
        x = (mt ** 3 * p0[0] + 3 * mt * mt * t * p1[0]
             + 3 * mt * t * t * p2[0] + t ** 3 * p3[0])
        y = (mt ** 3 * p0[1] + 3 * mt * mt * t * p1[1]
             + 3 * mt * t * t * p2[1] + t ** 3 * p3[1])
        pts.append((x, y))
    return pts


def wander(flip):
    def pt(x, y):
        return ((1 - x) * S if flip else x * S, y * S)
    pts = []
    pts += bezier(pt(-0.04, 0.16), pt(0.20, 0.07), pt(0.13, 0.27), pt(0.40, 0.25))
    pts += bezier(pt(0.40, 0.25), pt(0.62, 0.24), pt(0.83, 0.10), pt(0.78, 0.12))
    pts += bezier(pt(0.78, 0.12), pt(0.72, 0.30), pt(0.30, 0.45), pt(0.50, 0.54))
    pts += bezier(pt(0.50, 0.54), pt(0.72, 0.62), pt(1.00, 0.66), pt(0.84, 0.80))
    pts += bezier(pt(0.84, 0.80), pt(0.68, 0.94), pt(0.42, 0.90), pt(0.30, 0.97))
    pts += bezier(pt(0.30, 0.97), pt(0.55, 1.02), pt(0.82, 0.88), pt(1.04, 0.93))
    return pts


d.line(wander(True), fill=(232, 168, 124), width=16, joint="curve")
d.line(wander(False), fill=(217, 119, 87), width=30, joint="curve")

ov = Image.new("RGBA", (S, S), (0, 0, 0, 0))
od = ImageDraw.Draw(ov)
od.polygon([(S * 0.16, 0), (S * 0.44, 0), (S * 0.20, S), (0, S * 0.72)],
           fill=(255, 255, 255, 46))
img = Image.alpha_composite(
    img.convert("RGBA"), ov.filter(ImageFilter.GaussianBlur(18))).convert("RGB")

out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
img.save(out)
print("wrote", out, img.size, img.mode)
