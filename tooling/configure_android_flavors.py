#!/usr/bin/env python3
"""Add distinct Android application IDs and names for organization/developer builds."""
from pathlib import Path
import re

candidates = [Path("android/app/build.gradle.kts"), Path("android/app/build.gradle")]
gradle = next((path for path in candidates if path.exists()), None)
if gradle is None:
    raise SystemExit("Android app Gradle file not found")

source = gradle.read_text()
if "productFlavors" in source:
    raise SystemExit("Android product flavors already exist; refusing to append duplicates")

if gradle.name.endswith(".kts"):
    block = """
    buildFeatures {
        resValues = true
    }
    flavorDimensions += "edition"
    productFlavors {
        create("organization") {
            dimension = "edition"
            resValue("string", "app_name", "NaeemSoft WMS")
        }
        create("developer") {
            dimension = "edition"
            applicationIdSuffix = ".developer"
            versionNameSuffix = "-developer"
            resValue("string", "app_name", "NaeemSoft Developer")
        }
    }
"""
else:
    block = """
    flavorDimensions "edition"
    productFlavors {
        organization {
            dimension "edition"
            resValue "string", "app_name", "NaeemSoft WMS"
        }
        developer {
            dimension "edition"
            applicationIdSuffix ".developer"
            versionNameSuffix "-developer"
            resValue "string", "app_name", "NaeemSoft Developer"
        }
    }
"""

match = re.search(r"(?m)^android\s*\{", source)
if not match:
    raise SystemExit("Could not locate top-level android block")

depth = 0
quote = None
escape = False
line_comment = False
block_comment = False
insert_at = None
start = source.find("{", match.start())
for i in range(start, len(source)):
    ch = source[i]
    nxt = source[i + 1] if i + 1 < len(source) else ""
    if line_comment:
        if ch == "\n":
            line_comment = False
        continue
    if block_comment:
        if ch == "*" and nxt == "/":
            block_comment = False
        continue
    if quote:
        if escape:
            escape = False
        elif ch == "\\":
            escape = True
        elif ch == quote:
            quote = None
        continue
    if ch == "/" and nxt == "/":
        line_comment = True
        continue
    if ch == "/" and nxt == "*":
        block_comment = True
        continue
    if ch in ("'", '"'):
        quote = ch
        continue
    if ch == "{":
        depth += 1
    elif ch == "}":
        depth -= 1
        if depth == 0:
            insert_at = i
            break

if insert_at is None:
    raise SystemExit("Could not find closing brace for android block")

source = source[:insert_at] + block + source[insert_at:]
gradle.write_text(source)

manifest = Path("android/app/src/main/AndroidManifest.xml")
if manifest.exists():
    manifest_text = manifest.read_text()
    manifest_text, count = re.subn(
        r'android:label="[^"]+"',
        'android:label="@string/app_name"',
        manifest_text,
        count=1,
    )
    if count != 1:
        raise SystemExit("Could not set Android application label to flavor resource")
    if 'android:allowBackup=' not in manifest_text:
        manifest_text = manifest_text.replace(
            '<application',
            '<application android:allowBackup="false"',
            1,
        )
    manifest.write_text(manifest_text)

print(f"Configured organization/developer flavors in {gradle}")
