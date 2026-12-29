#!/usr/bin/env python3
"""Create the Windows executable icon from the exact PNG used by Android branding."""
from pathlib import Path
from PIL import Image

source = Path("tooling/naeemsoft_icon.png")
target = Path("windows/runner/resources/app_icon.ico")

if not source.is_file():
    raise SystemExit(f"Approved shared app icon is missing: {source}")
if not target.parent.is_dir():
    raise SystemExit(f"Flutter Windows runner resources directory is missing: {target.parent}")

with Image.open(source) as original:
    image = original.convert("RGBA")
    if image.width != image.height:
        raise SystemExit(f"App icon must be square; got {image.width}x{image.height}")
    image.save(
        target,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48),
               (64, 64), (128, 128), (256, 256)],
    )

with Image.open(target) as generated:
    if generated.format != "ICO":
        raise SystemExit("Generated Windows app icon is not a valid ICO file")

print(f"Windows app icon generated from {source}: {target}")
