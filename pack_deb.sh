#!/bin/bash
# Упаковка .deb (только если нужен твик под jailbreak; для sideload-goods не обязателен)
set -euo pipefail
cd "$(dirname "$0")"

DY="${1:-build/HOST38.dylib}"
OUT_REL="${2:-HOST38_1.0.0_iphoneos-arm64.deb}"
OUT_ABS="$(pwd)/$OUT_REL"

ROOT="$(mktemp -d)"
mkdir -p "$ROOT/data/Library/MobileSubstrate/DynamicLibraries" "$ROOT/control"

cp "$DY" "$ROOT/data/Library/MobileSubstrate/DynamicLibraries/HOST38.dylib"
cp "layout/Library/MobileSubstrate/DynamicLibraries/HOST38.plist" \
   "$ROOT/data/Library/MobileSubstrate/DynamicLibraries/HOST38.plist"

cat > "$ROOT/control/control" <<'EOF'
Package: com.host38.rewrite
Name: HOST38 Rewrite
Version: 1.0.0
Architecture: iphoneos-arm64
Description: Rewrites blocked hosts to custom server
Maintainer: host38
Author: host38
Section: Tweaks
Depends: mobilesubstrate
EOF

echo "2.0" > "$ROOT/debian-binary"

( cd "$ROOT/data" && tar -czf "$ROOT/data.tar.gz" ./Library )
( cd "$ROOT/control" && tar -czf "$ROOT/control.tar.gz" ./control )

( cd "$ROOT" && ar -r "$OUT_ABS" debian-binary control.tar.gz data.tar.gz >/dev/null 2>&1 )

dpkg-deb -I "$OUT_ABS" >/dev/null 2>&1 && echo "[*] deb валиден" || echo "[!] dpkg-deb нет — пропускаю проверку"
ls -la "$OUT_ABS"
rm -rf "$ROOT"
echo "OK: $OUT_REL"
