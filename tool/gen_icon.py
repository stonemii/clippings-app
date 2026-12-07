"""生成「剪藏库」应用图标：三根书脊（三色）。

设计说明：
- 白底，三根并排圆角竖条，像立着的三本书
- 三色各不相同且明度接近，视觉重心不偏向任何一侧：
  深绿 #2F6A54 / 暖橙 #D9822B / 藏蓝 #35506B
- 条宽 68、间距 10、高 248、圆角 32；整体落在自适应安全圆内（半径约 170）
- 全部几何绘制，4 倍超采样后 LANCZOS 缩放

输出：
- design/icon/icon-512.png、icon-1024.png、icon-48-preview.png
- android/app/src/main/res/mipmap-*/ic_launcher.png（传统图标）
- android/app/src/main/res/mipmap-*/ic_launcher_foreground.png（自适应前景）
- mipmap-anydpi-v26/ic_launcher.xml + values/ic_launcher_background.xml
"""

from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android" / "app" / "src" / "main" / "res"
OUT = ROOT / "design" / "icon"

S = 4
BASE = 512
W = BASE * S

WHITE = (255, 255, 255)
GREEN = (47, 106, 84)
ORANGE = (217, 130, 43)
NAVY = (53, 80, 107)

WIDTH = 68
GAP = 10
Y0, Y1 = 132, 380
RADIUS = 32
COLORS = [GREEN, ORANGE, NAVY]

LEGACY_SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
FOREGROUND_SIZES = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}


def rounded_mask(size: int, radius: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)
    return mask


def bars_layer() -> Image.Image:
    total = len(COLORS) * WIDTH + (len(COLORS) - 1) * GAP
    left = (BASE - total) // 2
    layer = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for index, color in enumerate(COLORS):
        x0 = left + index * (WIDTH + GAP)
        d.rounded_rectangle(
            [x0 * S, Y0 * S, (x0 + WIDTH) * S, Y1 * S],
            radius=RADIUS * S,
            fill=color + (255,),
        )
    return layer


def legacy(size: int, bars: Image.Image) -> Image.Image:
    canvas = Image.new("RGBA", (W, W), WHITE + (255,))
    canvas.alpha_composite(bars)
    canvas.putalpha(
        ImageChops.multiply(canvas.getchannel("A"), rounded_mask(W, int(BASE * 0.22 * S)))
    )
    return canvas.resize((size, size), Image.LANCZOS)


def main() -> None:
    bars = bars_layer()
    OUT.mkdir(parents=True, exist_ok=True)

    for name, size in LEGACY_SIZES.items():
        folder = RES / f"mipmap-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        legacy(size, bars).save(folder / "ic_launcher.png", optimize=True)
    for name, size in FOREGROUND_SIZES.items():
        folder = RES / f"mipmap-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        bars.resize((size, size), Image.LANCZOS).save(
            folder / "ic_launcher_foreground.png", optimize=True
        )

    (RES / "mipmap-anydpi-v26").mkdir(parents=True, exist_ok=True)
    (RES / "mipmap-anydpi-v26" / "ic_launcher.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n",
        encoding="utf-8",
    )
    (RES / "values" / "ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        '    <color name="ic_launcher_background">#FFFFFF</color>\n'
        "</resources>\n",
        encoding="utf-8",
    )

    legacy(1024, bars).save(OUT / "icon-1024.png", optimize=True)
    legacy(512, bars).save(OUT / "icon-512.png", optimize=True)
    legacy(48, bars).resize((288, 288), Image.NEAREST).save(OUT / "icon-48-preview.png", optimize=True)
    print("icon generated:", OUT / "icon-512.png")


if __name__ == "__main__":
    main()
