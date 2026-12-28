#!/bin/bash
# Сборка HOST38.dylib (macOS / GitHub Actions, нужен Xcode Command Line Tools)
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="build"
mkdir -p "$OUT"

COMMON=(
  -fobjc-arc -O2 -dynamiclib
  -isysroot "$SDK"
  -framework Foundation
  -undefined dynamic_lookup
  -Wno-deprecated-declarations
  -install_name "@rpath/HOST38.dylib"
)

echo "[*] arm64 ..."
xcrun --sdk iphoneos clang "${COMMON[@]}" -target arm64-apple-ios12.0 \
  -o "$OUT/HOST38_arm64.dylib" src/Tweak.m

echo "[*] arm64e ..."
if xcrun --sdk iphoneos clang "${COMMON[@]}" -target arm64e-apple-ios12.0 \
     -o "$OUT/HOST38_arm64e.dylib" src/Tweak.m 2>/dev/null; then
  lipo -create "$OUT/HOST38_arm64.dylib" "$OUT/HOST38_arm64e.dylib" -output "$OUT/HOST38.dylib"
else
  echo "[!] arm64e не собрался (нормально для старых SDK) — берём только arm64"
  cp "$OUT/HOST38_arm64.dylib" "$OUT/HOST38.dylib"
fi

lipo -info "$OUT/HOST38.dylib"

if command -v ldid >/dev/null 2>&1; then
  ldid -S "$OUT/HOST38.dylib"
  echo "[*] подписан ldid"
fi

ls -la "$OUT"
echo "OK: $OUT/HOST38.dylib"
