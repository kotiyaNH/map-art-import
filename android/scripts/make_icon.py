#!/usr/bin/env python3
"""安卓图标旧版 mipmap PNG 生成（与 iOS make_icon.py 同一画面）：
全幅像素地形 + 羊皮纸内嵌圆角 + 红叉 + 玻璃虹彩。正常走自适应图标矢量层，
此脚本供需要 PNG 兜底时生成各密度 mipmap。用法: python3 make_icon.py <res目录>"""
import sys, os, random
from PIL import Image, ImageDraw
random.seed(11)
S = 432
cols = [(120,180,90),(90,160,80),(70,140,190),(210,195,130),(100,170,100),(160,140,100),(80,150,70)]
img = Image.new("RGB", (S, S), (90, 160, 80)); d = ImageDraw.Draw(img, "RGBA"); k = S/108
cell = 6.75*k
for gy in range(16):
    for gx in range(16):
        d.rectangle([gx*cell, gy*cell, (gx+1)*cell, (gy+1)*cell], fill=cols[random.randrange(len(cols))])
R = lambda v: v*k
d.rounded_rectangle([R(27),R(27),R(81),R(81)], radius=R(13), fill=(232,218,175))
d.rectangle([R(27),R(27),R(81),R(46)], fill=(77,200,255,51))
d.rectangle([R(27),R(68),R(81),R(81)], fill=(122,92,255,64))
d.polygon([(R(36),R(27)),(R(50),R(27)),(R(38),R(81)),(R(30),R(81)),(R(27),R(74)),(R(27),R(58))], fill=(255,255,255,89))
d.rounded_rectangle([R(33),R(33),R(75),R(75)], radius=R(9), outline=(150,115,65), width=int(R(1.6)))
for x,y in [(38,70),(44,64),(50,58),(56,52)]:
    d.ellipse([R(x-2.1),R(y-2.1),R(x+2.1),R(y+2.1)], fill=(90,60,35))
d.line([R(63),R(38),R(73),R(48)], fill=(200,40,40), width=int(R(4.6)))
d.line([R(73),R(38),R(63),R(48)], fill=(200,40,40), width=int(R(4.6)))
d.rounded_rectangle([R(27),R(27),R(81),R(81)], radius=R(13), outline=(120,90,50), width=int(R(3.2)))
res = sys.argv[1] if len(sys.argv) > 1 else "app/src/main/res"
for name, size in [("mdpi",48),("hdpi",72),("xhdpi",96),("xxhdpi",144),("xxxhdpi",192)]:
    out = os.path.join(res, f"mipmap-{name}"); os.makedirs(out, exist_ok=True)
    img.resize((size,size)).save(os.path.join(out, "ic_launcher.png"))
    print("wrote", out, size)
