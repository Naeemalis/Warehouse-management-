#!/usr/bin/env python3
"""Configure Android release signing from GitHub Actions secrets.

Required repository secrets:
  ANDROID_KEYSTORE_BASE64
  ANDROID_KEY_ALIAS
  ANDROID_KEY_PASSWORD
  ANDROID_KEYSTORE_PASSWORD

When secrets are absent, the CI build remains a test build and is NOT suitable
for upload to Google Play.
"""
from pathlib import Path
import base64
import os
import re
import sys

ANDROID = Path("android")
APP = ANDROID / "app"
GRADLE = APP / "build.gradle"
GRADLE_KTS = APP / "build.gradle.kts"


def set_output(value: bool) -> None:
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as stream:
            stream.write(f"signing_configured={'true' if value else 'false'}\n")


def main() -> None:
    names = (
        "ANDROID_KEYSTORE_BASE64",
        "ANDROID_KEY_ALIAS",
        "ANDROID_KEY_PASSWORD",
        "ANDROID_KEYSTORE_PASSWORD",
    )
    values = {name: os.environ.get(name, "") for name in names}
    present = [bool(value) for value in values.values()]

    if not any(present):
        print("Upload signing secrets are not configured; this run will produce CI test artifacts only.")
        set_output(False)
        return
    if not all(present):
        missing = [name for name, value in values.items() if not value]
        raise SystemExit("Missing required GitHub Actions secrets: " + ", ".join(missing))

    try:
        keystore_bytes = base64.b64decode(values["ANDROID_KEYSTORE_BASE64"], validate=True)
    except Exception as exc:
        raise SystemExit("ANDROID_KEYSTORE_BASE64 is not valid base64.") from exc
    if not keystore_bytes:
        raise SystemExit("Decoded upload keystore is empty.")

    APP.mkdir(parents=True, exist_ok=True)
    (APP / "upload-keystore.jks").write_bytes(keystore_bytes)

    def prop(value: str) -> str:
        return value.replace("\\", "\\\\").replace(":", "\\:").replace("=", "\\=")

    properties = (
        f"storePassword={prop(values['ANDROID_KEYSTORE_PASSWORD'])}\n"
        f"keyPassword={prop(values['ANDROID_KEY_PASSWORD'])}\n"
        f"keyAlias={prop(values['ANDROID_KEY_ALIAS'])}\n"
        "storeFile=upload-keystore.jks\n"
    )
    (ANDROID / "key.properties").write_text(properties, encoding="utf-8")

    gradle_file = GRADLE if GRADLE.exists() else GRADLE_KTS
    if not gradle_file.exists():
        raise SystemExit("Generated Android Gradle build file was not found.")
    source = gradle_file.read_text(encoding="utf-8")

    if gradle_file.suffix == ".kts":
        imports = "import java.io.FileInputStream\nimport java.util.Properties\n"
        if "import java.util.Properties" not in source:
            source = imports + source
        load_block = (
            '\nval keystoreProperties = Properties()\n'
            'val keystorePropertiesFile = rootProject.file("key.properties")\n'
            'if (keystorePropertiesFile.exists()) {\n'
            '    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n'
            '}\n\n'
        )
        signing_block = (
            '    signingConfigs {\n'
            '        create("release") {\n'
            '            keyAlias = keystoreProperties["keyAlias"] as String\n'
            '            keyPassword = keystoreProperties["keyPassword"] as String\n'
            '            storeFile = keystoreProperties["storeFile"]?.let { file(it as String) }\n'
            '            storePassword = keystoreProperties["storePassword"] as String\n'
            '        }\n'
            '    }\n\n'
        )
        if "val keystoreProperties = Properties()" not in source:
            source, count = re.subn(r'(?m)^android\\s*\\{', load_block + 'android {', source, count=1)
            if count != 1:
                raise SystemExit("Could not add upload-key properties to Kotlin Gradle file.")
        if 'create("release")' not in source:
            source, count = re.subn(r'(?m)^    buildTypes\\s*\\{', signing_block + '    buildTypes {', source, count=1)
            if count != 1:
                raise SystemExit("Could not add release signing configuration to Kotlin Gradle file.")
        source, count = re.subn(
            r'signingConfig\\s*=\\s*signingConfigs\\.getByName\\(["\\']debug["\\']\\)',
            'signingConfig = signingConfigs.getByName("release")',
            source,
            count=1,
        )
    else:
        load_block = (
            '\ndef keystoreProperties = new Properties()\n'
            'def keystorePropertiesFile = rootProject.file("key.properties")\n'
            'if (keystorePropertiesFile.exists()) {\n'
            '    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n'
            '}\n\n'
        )
        signing_block = (
            '    signingConfigs {\n'
            '        release {\n'
            "            keyAlias keystoreProperties['keyAlias']\n"
            "            keyPassword keystoreProperties['keyPassword']\n"
            "            storeFile keystoreProperties['storeFile'] ? file(keystoreProperties['storeFile']) : null\n"
            "            storePassword keystoreProperties['storePassword']\n"
            '        }\n'
            '    }\n\n'
        )
        if "def keystoreProperties = new Properties()" not in source:
            source, count = re.subn(r'(?m)^android\\s*\\{', load_block + 'android {', source, count=1)
            if count != 1:
                raise SystemExit("Could not add upload-key properties to Groovy Gradle file.")
        if "signingConfigs {" not in source:
            source, count = re.subn(r'(?m)^    buildTypes\\s*\\{', signing_block + '    buildTypes {', source, count=1)
            if count != 1:
                raise SystemExit("Could not add release signing configuration to Groovy Gradle file.")
        source, count = re.subn(
            r'signingConfig\\s*(?:=\\s*)?signingConfigs(?:\\.debug|\\.getByName\\(["\\']debug["\\']\\))',
            'signingConfig signingConfigs.release',
            source,
            count=1,
        )

    if count != 1:
        raise SystemExit("Could not replace the generated debug signing configuration; refusing to create a misleading Play artifact.")

    gradle_file.write_text(source, encoding="utf-8")
    print("Google Play upload signing is configured from repository secrets.")
    set_output(True)


if __name__ == "__main__":
    main()
