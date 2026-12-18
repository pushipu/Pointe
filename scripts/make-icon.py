#!/usr/bin/env python3
"""Generate macOS squircle-masked AppIcon.icns and in-app preview PNG from Resources/AppIcon-source.png."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Resources/AppIcon-source.png"
OUT_ICNS = ROOT / "Resources/AppIcon.icns"
OUT_PREVIEW = ROOT / "Sources/PointeCore/Resources/AppIconPreview.png"


def make_squircle_icon(source: Image.Image, canvas_size: int = 1024) -> Image.Image:
    # Apple HIG macOS app icon geometry: 824x824 rounded rect (radius ~185.4) inside 1024x1024 canvas.
    scale = canvas_size / 1024.0
    box = int(round(824 * scale))
    radius = int(round(186 * scale))
    offset = (canvas_size - box) // 2

    art = source.convert("RGBA").resize((box, box), Image.Resampling.LANCZOS)

    mask = Image.new("L", (box, box), 0)
    mdraw = ImageDraw.Draw(mask)
    mdraw.rounded_rectangle([0, 0, box - 1, box - 1], radius=radius, fill=255)

    # Subtle ambient drop shadow matching macOS Dock icon elevation
    shadow = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    sdraw = ImageDraw.Draw(shadow)
    sy = offset + int(round(16 * scale))
    sdraw.rounded_rectangle([offset, sy, offset + box - 1, sy + box - 1], radius=radius, fill=(0, 0, 0, 96))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=22 * scale))

    rounded = Image.new("RGBA", (box, box), (0, 0, 0, 0))
    rounded.paste(art, (0, 0), mask)

    # Crisp subtle top-lit specular glass rim
    rim = Image.new("RGBA", (box, box), (0, 0, 0, 0))
    rdraw = ImageDraw.Draw(rim)
    rdraw.rounded_rectangle(
        [int(round(2 * scale)), int(round(2 * scale)), box - 1 - int(round(2 * scale)), box - 1 - int(round(2 * scale))],
        radius=max(1, radius - int(round(2 * scale))),
        outline=(255, 255, 255, 48),
        width=max(1, int(round(4 * scale))),
    )
    rounded = Image.alpha_composite(rounded, rim)

    canvas = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    canvas = Image.alpha_composite(canvas, shadow)
    canvas.alpha_composite(rounded, (offset, offset))
    return canvas


def main() -> int:
    if not SOURCE.is_file():
        print(f"ERROR: missing {SOURCE}", file=sys.stderr)
        return 1

    src = Image.open(SOURCE)
    # In-app preview (full-bleed square; SwiftUI clips its own concentric rounded rect)
    preview = src.convert("RGBA").resize((256, 256), Image.Resampling.LANCZOS)
    OUT_PREVIEW.parent.mkdir(parents=True, exist_ok=True)
    preview.save(OUT_PREVIEW, "PNG")

    master = make_squircle_icon(src, 1024)
    sizes = [16, 32, 128, 256, 512]
    with tempfile.TemporaryDirectory(prefix="pointe-iconset-") as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for pt in sizes:
            master.resize((pt, pt), Image.Resampling.LANCZOS).save(iconset / f"icon_{pt}x{pt}.png", "PNG")
            px = pt * 2
            master.resize((px, px), Image.Resampling.LANCZOS).save(iconset / f"icon_{pt}x{pt}@2x.png", "PNG")
        OUT_ICNS.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(OUT_ICNS)], check=True)

    print(f"Generated {OUT_ICNS.relative_to(ROOT)} and {OUT_PREVIEW.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
