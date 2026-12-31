#!/usr/bin/env bash
set -euo pipefail

# Builds a signed installable Android APK directly using Android SDK build-tools
# (zero external Maven downloads required).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$SCRIPT_DIR/app"
SRC_DIR="$APP_DIR/src/main"
ASSETS_DIR="$SRC_DIR/assets"
BUILD_DIR="$SCRIPT_DIR/build"

ANDROID_HOME="${ANDROID_HOME:-/opt/android-sdk}"
PLATFORM_JAR="$ANDROID_HOME/platforms/android-35/android.jar"
BUILD_TOOLS="$ANDROID_HOME/build-tools/35.0.0"

AAPT2="$BUILD_TOOLS/aapt2"
D8="$BUILD_TOOLS/d8"
ZIPALIGN="$BUILD_TOOLS/zipalign"
APKSIGNER="$BUILD_TOOLS/apksigner"

for tool in "$AAPT2" "$D8" "$ZIPALIGN" "$APKSIGNER" javac keytool; do
  if ! command -v "$tool" >/dev/null 2>&1 && [ ! -x "$tool" ]; then
    echo "Missing required tool: $tool" >&2
    exit 1
  fi
done

if [ ! -f "$PLATFORM_JAR" ]; then
  echo "Missing Android platform jar: $PLATFORM_JAR" >&2
  exit 1
fi

echo "==> Syncing web game files into Android assets..."
rm -rf "$ASSETS_DIR" "$BUILD_DIR"
mkdir -p "$ASSETS_DIR" "$BUILD_DIR/compiled" "$BUILD_DIR/gen" "$BUILD_DIR/classes" "$BUILD_DIR/dex" "$SCRIPT_DIR/out"

cp "$REPO_ROOT/index.html" "$ASSETS_DIR/index.html"
cp "$REPO_ROOT/manifest.json" "$ASSETS_DIR/manifest.json"
cp "$REPO_ROOT/icon-512.png" "$ASSETS_DIR/icon-512.png"

echo "==> Compiling resources with aapt2..."
"$AAPT2" compile --dir "$SRC_DIR/res" -o "$BUILD_DIR/compiled/res.zip"

echo "==> Linking resources and assets..."
"$AAPT2" link \
  -o "$BUILD_DIR/unaligned.apk" \
  -I "$PLATFORM_JAR" \
  --manifest "$SRC_DIR/AndroidManifest.xml" \
  --java "$BUILD_DIR/gen" \
  -A "$ASSETS_DIR" \
  --auto-add-overlay \
  "$BUILD_DIR/compiled/res.zip"

echo "==> Compiling Java sources..."
javac -source 11 -target 11 \
  -encoding UTF-8 \
  -Xlint:-options \
  -classpath "$PLATFORM_JAR" \
  -d "$BUILD_DIR/classes" \
  $(find "$SRC_DIR/java" "$BUILD_DIR/gen" -name "*.java")

echo "==> Converting bytecode to DEX with d8..."
"$D8" \
  --lib "$PLATFORM_JAR" \
  --min-api 23 \
  --output "$BUILD_DIR/dex" \
  $(find "$BUILD_DIR/classes" -name "*.class")

echo "==> Packaging classes.dex into APK..."
cp "$BUILD_DIR/unaligned.apk" "$BUILD_DIR/with-dex.apk"
(cd "$BUILD_DIR/dex" && zip -q -u "$BUILD_DIR/with-dex.apk" classes.dex)

echo "==> Aligning APK..."
"$ZIPALIGN" -f -p 4 "$BUILD_DIR/with-dex.apk" "$BUILD_DIR/aligned.apk"

KEYSTORE="$BUILD_DIR/debug.keystore"
if [ -n "${ANDROID_KEYSTORE_PATH:-}" ] && [ -f "$ANDROID_KEYSTORE_PATH" ]; then
  KEYSTORE="$ANDROID_KEYSTORE_PATH"
  KS_PASS="${ANDROID_KEYSTORE_PASS:-android}"
  KEY_ALIAS="${ANDROID_KEY_ALIAS:-androiddebugkey}"
  KEY_PASS="${ANDROID_KEY_PASS:-$KS_PASS}"
else
  echo "==> Generating ephemeral signing keystore..."
  keytool -genkeypair \
    -keystore "$KEYSTORE" \
    -storepass android \
    -keypass android \
    -alias androiddebugkey \
    -dname "CN=RiddleUp,O=MoHa,C=SA" \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 >/dev/null 2>&1
  KS_PASS="android"
  KEY_ALIAS="androiddebugkey"
  KEY_PASS="android"
fi

OUT_APK="$SCRIPT_DIR/out/RiddleUp.apk"
echo "==> Signing APK..."
"$APKSIGNER" sign \
  --ks "$KEYSTORE" \
  --ks-pass "pass:$KS_PASS" \
  --ks-key-alias "$KEY_ALIAS" \
  --key-pass "pass:$KEY_PASS" \
  --out "$OUT_APK" \
  "$BUILD_DIR/aligned.apk"

echo "==> Verifying APK signature..."
"$APKSIGNER" verify --verbose "$OUT_APK" | head -n 10
echo "==> Built successfully: $OUT_APK ($(du -h "$OUT_APK" | cut -f1))"
