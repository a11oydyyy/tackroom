# /// script
# requires-python = ">=3.10"
# dependencies = ["Pillow>=10"]
# ///
"""Build the macOS iconset from the approved transparent Tackroom master."""

import sys
from pathlib import Path

from PIL import Image, ImageFilter


def build(master: Path, output: Path) -> None:
    with Image.open(master) as image:
        if image.size != (2048, 2048) or image.mode != "RGBA":
            raise ValueError("Expected a 2048 × 2048 RGBA master")
        output.mkdir(parents=True, exist_ok=True)
        for points in (16, 32, 128, 256, 512):
            for scale, suffix in ((1, ""), (2, "@2x")):
                size = points * scale
                path = output / f"icon_{points}x{points}{suffix}.png"
                icon = image.resize((size, size), Image.Resampling.LANCZOS)
                if size <= 64:
                    # Match the small proofs without sharpening the transparent edge.
                    red, green, blue, alpha = icon.split()
                    rgb = Image.merge("RGB", (red, green, blue)).filter(
                        ImageFilter.UnsharpMask(radius=0.7, percent=55, threshold=2)
                    )
                    icon = Image.merge("RGBA", (*rgb.split(), alpha))
                icon.save(path)


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
