#!/usr/bin/env bash
# Builds libbitchord_analysis for the desktop JVM and drops it into
# sonora-desktop's resources, where DesktopAutoMixEngine extracts and loads it.
#
# Requires: cmake, a C++17 compiler, and a JDK (for jni.h; JAVA_HOME helps).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="$HERE/build"

case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  PLAT=linux-x86_64;  LIB=libbitchord_analysis.so ;;
    Linux-aarch64) PLAT=linux-aarch64; LIB=libbitchord_analysis.so ;;
    Darwin-*)      PLAT=macos-$(uname -m); LIB=libbitchord_analysis.dylib ;;
    *) echo "Unsupported platform: $(uname -s)-$(uname -m)"; exit 1 ;;
esac

cmake -S "$HERE" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release
cmake --build "$BUILD" --config Release -j"$(nproc 2>/dev/null || echo 4)"

OUT="$ROOT/sonora-desktop/src/main/resources/native/$PLAT"
mkdir -p "$OUT"
cp "$BUILD/$LIB" "$OUT/$LIB"
echo "Installed $OUT/$LIB"
