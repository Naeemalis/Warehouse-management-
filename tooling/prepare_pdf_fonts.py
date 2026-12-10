#!/usr/bin/env python3
"""Build static Noto Naskh Arabic regular/bold fonts from the bundled variable font."""
import base64
from pathlib import Path
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

root = Path(__file__).resolve().parents[1]
source = root / "tooling/fonts/NotoNaskhArabic-variable.ttf.b64"
font_bytes = base64.b64decode(source.read_text(encoding="ascii"))
out = root / "assets/fonts"
out.mkdir(parents=True, exist_ok=True)

for weight, filename in ((400, "NotoNaskhArabic-Regular.ttf"), (700, "NotoNaskhArabic-Bold.ttf")):
    font = TTFont(__import__("io").BytesIO(font_bytes))
    static_font = instantiateVariableFont(font, {"wght": weight}, inplace=True)
    static_font.save(out / filename)
    print(f"Generated {filename} at weight {weight}")
