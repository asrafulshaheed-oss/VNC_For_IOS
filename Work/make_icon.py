#!/usr/bin/env python3
"""Generate the VNC Guard app icon set."""
import os
from PIL import Image, ImageDraw, ImageFont

OUT = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/Source_code/ios/Resources/Icons"
os.makedirs(OUT, exist_ok=True)

S = 1024
img = Image.new("RGB", (S, S), "#0b1117")
d = ImageDraw.Draw(img)

# Rounded card
d.rounded_rectangle([40, 40, S - 40, S - 40], radius=210, fill="#101d26", outline="#1f3a47", width=8)

# Green ring
cx, cy, r = S // 2, 430, 250
d.ellipse([cx - r, cy - r, cx + r, cy + r], outline="#10b981", width=46)

# Screen inside the ring
d.rounded_rectangle([cx - 150, cy - 105, cx + 150, cy + 105], radius=26, fill="#0b1117", outline="#e6f1f8", width=14)
d.rounded_rectangle([cx - 118, cy - 74, cx + 118, cy + 74], radius=14, fill="#10b981")

# Cursor / eye dot
d.ellipse([cx - 26, cy - 26, cx + 26, cy + 26], fill="#0b1117")

# Wordmark
font = ImageFont.truetype("/usr/share/fonts/liberation/LiberationSans-Bold.ttf", 150)
text = "VNC"
box = d.textbbox((0, 0), text, font=font)
tw, th = box[2] - box[0], box[3] - box[1]
d.text(((S - tw) / 2 - box[0], 780 - box[1]), text, font=font, fill="#e6f1f8")

font2 = ImageFont.truetype("/usr/share/fonts/liberation/LiberationSans-Bold.ttf", 74)
text2 = "GUARD"
box2 = d.textbbox((0, 0), text2, font=font2)
tw2 = box2[2] - box2[0]
d.text(((S - tw2) / 2 - box2[0], 925 - box2[1]), text2, font=font2, fill="#10b981")

sizes = {
    "AppIcon60x60@2x.png": 120,
    "AppIcon60x60@3x.png": 180,
    "AppIcon76x76@2x.png": 152,
    "AppIcon1024.png": 1024,
}
for name, px in sizes.items():
    img.resize((px, px), Image.LANCZOS).save(os.path.join(OUT, name), "PNG")
print("icons written:", ", ".join(sorted(sizes)))
