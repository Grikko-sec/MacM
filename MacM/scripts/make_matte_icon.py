"""로고의 M 모양을 그대로 따라, 어두운 무광 바탕에 광택 없는 단색 M을 얹은 아이콘(.icns)을 만든다.
사용: python3 scripts/make_matte_icon.py Resources/AppIcon.icns Resources/AppIcon-1024.png"""
import subprocess, sys, tempfile
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

out_icns, out_png = map(Path, sys.argv[1:3])

# 원본 로고(AppIcon 1024 격자)의 M 윤곽. 왼쪽 조각과 오른쪽 조각이 가운데 세로선에서 만난다.
LEFT = [(208, 278), (345, 278), (512, 495), (512, 712), (355, 520), (355, 748), (208, 748)]
RIGHT = [(1024 - x, y) for x, y in LEFT]
SS = 4  # 크게 그린 뒤 줄여 모서리를 매끄럽게 한다.

def m_mask():
    mask = Image.new("L", (1024 * SS, 1024 * SS), 0)
    draw = ImageDraw.Draw(mask)
    for piece in (LEFT, RIGHT):
        draw.polygon([(x * SS, y * SS) for x, y in piece], fill=255)
    # 흐리게 한 뒤 다시 자르면 꼭짓점이 둥글어진다(원본의 둥근 모서리).
    return mask.filter(ImageFilter.GaussianBlur(9 * SS)).point(lambda v: 255 if v > 128 else 0)

SIZE, BODY, OFFSET, RADIUS = 1024, 824, 100, 185
canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))

# 바탕: 무광 차콜, 위에서 아래로 아주 옅은 명암만 둔다.
body_mask = Image.new("L", (SIZE, SIZE), 0)
ImageDraw.Draw(body_mask).rounded_rectangle(
    (OFFSET, OFFSET, OFFSET + BODY, OFFSET + BODY), RADIUS, fill=255)
shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
shadow.paste((0, 0, 0, 110), (0, 10), body_mask)
canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(14)))
gradient = Image.linear_gradient("L").resize((SIZE, SIZE))
top, bottom = (40, 43, 50), (26, 28, 34)
fill = Image.merge("RGB", [
    gradient.point(lambda v, a=a, z=z: int(a + (z - a) * v / 255)) for a, z in zip(top, bottom)
]).convert("RGBA")
fill.putalpha(body_mask)
canvas = Image.alpha_composite(canvas, fill)
# 가장자리 안쪽 아주 얇은 밝은 선(시스템 아이콘의 테두리감)
edge = ImageChops.subtract(body_mask, body_mask.filter(ImageFilter.MinFilter(5)))
canvas = Image.alpha_composite(canvas, Image.merge("RGBA", (
    Image.new("L", (SIZE, SIZE), 255),) * 3 + (edge.point(lambda v: v * 18 // 255),)))

# M: 바탕 폭의 약 60%. 왼쪽은 밝은 하늘색, 오른쪽은 조금 짙은 파랑. 광택·그라데이션 없음.
mask = m_mask()
box = mask.getbbox()
scale = BODY * 0.60 / ((box[2] - box[0]) / SS)
full = mask.crop(box)
size = (round(full.width / SS * scale), round(full.height / SS * scale))
split = round((512 * SS - box[0]) / SS * scale)
full = full.resize(size, Image.LANCZOS)
pos = ((SIZE - size[0]) // 2, (SIZE - size[1]) // 2)
for (x0, x1), color in (((0, split), (120, 186, 255)), ((split, size[0]), (52, 140, 235))):
    part = Image.new("L", size, 0)
    part.paste(full.crop((x0, 0, x1, size[1])), (x0, 0))
    layer = Image.new("RGBA", (SIZE, SIZE), color + (0,))
    alpha = Image.new("L", (SIZE, SIZE), 0)
    alpha.paste(part, pos)
    layer.putalpha(alpha)
    canvas = Image.alpha_composite(canvas, layer)

canvas.save(out_png)
with tempfile.TemporaryDirectory() as tmp:
    iconset = Path(tmp) / "AppIcon.iconset"
    iconset.mkdir()
    for s in (16, 32, 128, 256, 512):
        canvas.resize((s, s), Image.LANCZOS).save(iconset / f"icon_{s}x{s}.png")
        canvas.resize((s * 2, s * 2), Image.LANCZOS).save(iconset / f"icon_{s}x{s}@2x.png")
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out_icns)], check=True)
print("wrote", out_icns, out_png)
