"""로고 원본에서 바깥 어두운 배경을 걷어 내고 macOS 아이콘(.icns)을 만든다."""
import subprocess, sys, tempfile
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

src, out_icns, out_png = map(Path, sys.argv[1:4])
img = Image.open(src).convert("RGB")
w, h = img.size

# 네 모서리에서 채우기를 시작해, 배경(어두운 회색, 파란 기운 없음)과 이어진 영역만 투명하게 만든다.
from collections import deque
px = img.load()
def is_background(x, y):
    r, g, b = px[x, y]
    return b - max(r, g) < 18 and max(r, g, b) < 70
bg = Image.new("L", (w, h), 0)
bgp = bg.load()
queue = deque([(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)])
while queue:
    x, y = queue.popleft()
    if not (0 <= x < w and 0 <= y < h) or bgp[x, y] or not is_background(x, y):
        continue
    bgp[x, y] = 255
    queue.extend(((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)))
alpha = Image.eval(bg, lambda v: 255 - v).filter(ImageFilter.MinFilter(5)).filter(ImageFilter.GaussianBlur(1.2))
box = alpha.point(lambda v: 255 if v > 128 else 0).getbbox()
print("body box", box)

# 정사각형 824px 본체(macOS 아이콘 격자)로 맞춘다.
S = 824
body = img.crop(box).convert("RGBA")
body.putalpha(alpha.crop(box))
body = body.resize((S, S), Image.LANCZOS)
mask = body.getchannel("A")

canvas = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
# 시스템 아이콘처럼 아래쪽에 옅은 그림자
shadow = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
shadow.paste((0, 0, 0, 90), (100, 112), mask)
canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(12)))
layer = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
layer.paste(body, (100, 100), mask)
canvas = Image.alpha_composite(canvas, layer)
canvas.save(out_png)

with tempfile.TemporaryDirectory() as tmp:
    iconset = Path(tmp) / "AppIcon.iconset"
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        canvas.resize((size, size), Image.LANCZOS).save(iconset / f"icon_{size}x{size}.png")
        canvas.resize((size * 2, size * 2), Image.LANCZOS).save(iconset / f"icon_{size}x{size}@2x.png")
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out_icns)], check=True)
print("wrote", out_icns, out_png)
