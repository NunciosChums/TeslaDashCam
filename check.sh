#!/bin/bash
# 실제 TeslaCam 폴더에 코어 코드를 대 보는 점검 도구.
# UI 없이 돌기 때문에 폴더 해석·합성·SEI 이식이 맞았는지 바로 알 수 있다.
#
#   ./check.sh ~/Downloads/sample [카메라]

set -euo pipefail
cd "$(dirname "$0")"

SDK=$(xcrun --show-sdk-path)
OUT=build/probe

mkdir -p build
NEWEST=$(find Sources/Core Tools/Probe -name '*.swift' -newer "$OUT" 2>/dev/null | head -1 || true)
if [ ! -x "$OUT" ] || [ -n "$NEWEST" ]; then
  echo "▸ 점검 도구 컴파일" >&2
  swiftc -O -target "$(uname -m)-apple-macos14.0" -sdk "$SDK" \
    -framework AVFoundation -framework AppKit -framework MapKit -framework Vision \
    -o "$OUT" Sources/Core/*.swift Tools/Probe/main.swift
fi

exec "$OUT" "$@"
