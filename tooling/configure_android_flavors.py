#!/usr/bin/env python3
"""Add distinct Android application IDs for organization and developer builds."""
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
    flavorDimensions += "edition"
    productFlavors {
        create("organization") {
            dimension = "edition"
        }
        create("developer") {
            dimension = "edition"
            applicationIdSuffix = ".developer"
            versionNameSuffix = "-developer"
        }
    }
"""
else:
    block = """
    flavorDimensions "edition"
    productFlavors {
        organization {
            dimension "edition"
        }
        developer {
            dimension "edition"
            applicationIdSuffix ".developer"
            versionNameSuffix "-developer"
        }
    }
"""

# Insert immediately before the closing brace of the top-level android block.
match = re.search(r"(?m)^android\\s*\\{", source)
if not match:
    raise SystemExit("Could not locate top-level android block")
depth = 0
quote = None
escape = False
comment = False
line_comment = False
insert_at = None
for i in range(source.find("{", match.start()), len(source)):
    ch = source[i]
    nxt = source[i + 1] if i + 1 < len(source) else ""
    if line_comment:
        if ch == "\\n":
            line_comment = False
        continue
    if comment:
        if ch == "*" and nxt == "/":
            comment = False
        continue
    if quote:
        if escape:
            escape = False
        elif ch == "\\\\":
            escape = True
        elif ch == quote:
            quote = None
        continue
    if ch == "/" and nxt == "/":
        line_comment = True
        continue
    if ch == "/" and nxt == "*":
        comment = True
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
print(f"Configured organization/developer flavors in {gradle}")
