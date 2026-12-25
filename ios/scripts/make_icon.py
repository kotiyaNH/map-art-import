#!/usr/bin/env python3
"""1024 图标：全幅不透明方形（无自带圆角/透明边，系统套圆角不露底）。
背景像素地形铺满全幅；羊皮纸地图内嵌留边，边框不贴边、圆角裁切不切边框。"""
import sys, random, math
from PIL import Image, ImageDraw, ImageFilter
random.seed(11)
S = 1024
img = Image.new("RGB", (S, S), (90, 160, 80))
d = ImageDraw.Draw(img)
cols = [(120,180,90),(90,160,80),(70,140,190),(210,195,130),(100,170,100),(160,140,100),(80,150,70)]
cell = 64
for gy in range(S // cell + 1):
    for gx in range(S // cell + 1):
        d.rectangle([gx*cell, gy*cell, gx*cell+cell, gy*cell+cell],
                    fill=cols[random.randrange(len(cols))])
# 羊皮纸内嵌（四周留 110，系统圆角半径内不碰边框）
m = 110
d.rounded_rectangle([m, m, S-m, S-m], radius=72, fill=(232, 218, 175),
                    outline=(120, 90, 50), width=30)
d.rounded_rectangle([m+52, m+52, S-m-52, S-m-52], radius=48,
                    outline=(150, 115, 65), width=12)
for i in range(5):
    px = 250 + i*96; py = S-300 - i*82
    d.ellipse([px, py, px+40, py+40], fill=(90, 60, 35))
cx, cy = S-330, 300
d.line([cx-80, cy-80, cx+80, cy+80], fill=(200, 40, 40), width=44)
d.line([cx+80, cy-80, cx-80, cy+80], fill=(200, 40, 40), width=44)
# 液态玻璃虹彩罩（只罩羊皮纸区，边缘渐隐）
ov = Image.new("RGBA", (S, S), (0, 0, 0, 0)); od = ImageDraw.Draw(ov)
for i in range(m, S-m):
    t = (i-m) / (S-2*m)
    cr = int(120 + 100*math.sin(t*3.14)); cg = int(200 - 70*t); cb = int(255 - 40*math.cos(t*3.14))
    od.line([(m, i), (S-m, i)], fill=(cr, cg, cb, int(14 + 60*abs(t-0.5)*2)))
od.polygon([(S*0.16, m), (S*0.44, m), (S*0.20, S-m), (m, S*0.72)], fill=(255, 255, 255, 72))
ov = ov.filter(ImageFilter.GaussianBlur(16))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([m, m, S-m, S-m], radius=72, fill=255)
img = Image.composite(Image.alpha_composite(img.convert("RGBA"), ov).convert("RGB"), img, mask)
d = ImageDraw.Draw(img)
d.rounded_rectangle([m, m, S-m, S-m], radius=72, outline=(120, 90, 50), width=30)
out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
img.save(out)
print("wrote", out, img.size, img.mode)
