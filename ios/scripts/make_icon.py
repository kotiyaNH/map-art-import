#!/usr/bin/env python3
"""生成 1024 图标：我的世界地图物品（羊皮纸像素地形+红叉）+ 液态玻璃虹彩罩。"""
import sys, random, math
from PIL import Image, ImageDraw, ImageFilter
random.seed(11)
S = 1024
img = Image.new("RGB", (S, S), (232, 218, 175))
d = ImageDraw.Draw(img)
cols = [(120,180,90),(90,160,80),(70,140,190),(210,195,130),(100,170,100),(160,140,100),(80,150,70)]
cell = 54
for _ in range(int(S*S/cell/cell*0.8)):
    px = random.randrange(0, S//cell)*cell; py = random.randrange(0, S//cell)*cell
    d.rectangle([px, py, px+cell, py+cell], fill=cols[random.randrange(len(cols))])
d.rectangle([0, 0, S-1, S-1], outline=(120, 90, 50), width=38)
d.rectangle([60, 60, S-61, S-61], outline=(150, 115, 65), width=14)
for i in range(6):
    px = 190 + i*114; py = S-240 - i*97
    d.ellipse([px, py, px+44, py+44], fill=(90, 60, 35))
cx, cy = S-296, 216
d.line([cx-92, cy-92, cx+92, cy+92], fill=(200, 40, 40), width=48)
d.line([cx+92, cy-92, cx-92, cy+92], fill=(200, 40, 40), width=48)
# 液态玻璃：虹彩渐变 + 斜向高光
ov = Image.new("RGBA", (S, S), (0, 0, 0, 0)); od = ImageDraw.Draw(ov)
for i in range(S):
    t = i / S
    cr = int(120 + 100*math.sin(t*3.14)); cg = int(200 - 70*t); cb = int(255 - 40*math.cos(t*3.14))
    od.line([(0, i), (S, i)], fill=(cr, cg, cb, int(16 + 72*abs(t-0.5)*2)))
od.polygon([(S*0.08, 0), (S*0.42, 0), (S*0.10, S), (0, S*0.72)], fill=(255, 255, 255, 86))
od.polygon([(S*0.48, 0), (S*0.58, 0), (S*0.26, S), (S*0.18, S)], fill=(255, 255, 255, 42))
ov = ov.filter(ImageFilter.GaussianBlur(16))
img = Image.alpha_composite(img.convert("RGBA"), ov).convert("RGB")
d = ImageDraw.Draw(img)
d.rectangle([0, 0, S-1, S-1], outline=(120, 90, 50), width=38)
d.rectangle([60, 60, S-61, S-61], outline=(150, 115, 65), width=14)
out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
img.save(out)
print("wrote", out)
