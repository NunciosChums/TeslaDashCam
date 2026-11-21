#!/bin/bash
# TeslaDashCam.app 빌드 스크립트
#
# Xcode 없이 Command Line Tools(`xcode-select --install`)만으로 빌드한다.
# 만들어진 .app 은 개발 도구가 전혀 없는 macOS 에서도 그대로 실행된다.
#
#   ./build.sh                기본: 현재 아키텍처용 릴리스 빌드
#   ./build.sh --debug        최적화 없이, 디버그 정보 포함
#   ./build.sh --universal    arm64 + x86_64 유니버설 바이너리
#   ./build.sh --run          빌드 후 바로 실행
#   ./build.sh --clean        build/ 를 비우고 처음부터

set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="TeslaDashCam"
BUNDLE_ID="com.teslacam.viewer"
MIN_MACOS="14.0"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"

MODE_FLAGS=(-O)
UNIVERSAL=0
RUN=0

for arg in "$@"; do
  case "$arg" in
    --debug)     MODE_FLAGS=(-Onone -g) ;;
    --universal) UNIVERSAL=1 ;;
    --run)       RUN=1 ;;
    --clean)     rm -rf "$BUILD_DIR" ;;
    -h|--help)   sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)           echo "알 수 없는 옵션: $arg" >&2; exit 2 ;;
  esac
done

# ---------- 준비물 확인 ----------

if ! command -v swiftc >/dev/null 2>&1; then
  cat >&2 <<'MSG'
Swift 컴파일러를 찾을 수 없습니다.

  xcode-select --install

로 Command Line Tools 를 설치하세요. Xcode 전체는 필요하지 않습니다.
MSG
  exit 1
fi

SDK=$(xcrun --show-sdk-path 2>/dev/null || true)
[ -n "$SDK" ] || { echo "macOS SDK 를 찾을 수 없습니다. xcode-select --install 후 다시 시도하세요." >&2; exit 1; }

SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name '*.swift' | sort)
[ ${#SOURCES[@]} -gt 0 ] || { echo "Sources/ 에 Swift 파일이 없습니다." >&2; exit 1; }

# ---------- 번들 껍데기 ----------

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# ---------- 컴파일 ----------

compile() {   # compile <arch> <출력경로>
  local arch=$1 out=$2
  swiftc "${MODE_FLAGS[@]}" \
    -parse-as-library \
    -target "$arch-apple-macos$MIN_MACOS" \
    -sdk "$SDK" \
    -module-name "$APP_NAME" \
    -framework AppKit -framework AVFoundation -framework AVKit \
    -framework CoreImage -framework CoreLocation -framework CoreMedia \
    -framework MapKit -framework SwiftUI -framework UniformTypeIdentifiers -framework Vision \
    -o "$out" \
    "${SOURCES[@]}"
}

HOST_ARCH=$(uname -m)
if [ "$UNIVERSAL" = 1 ]; then
  echo "▸ 컴파일 (arm64 + x86_64, ${#SOURCES[@]}개 파일)"
  mkdir -p "$BUILD_DIR/obj"
  compile arm64  "$BUILD_DIR/obj/$APP_NAME-arm64"
  compile x86_64 "$BUILD_DIR/obj/$APP_NAME-x86_64"
  lipo -create -output "$APP/Contents/MacOS/$APP_NAME" \
    "$BUILD_DIR/obj/$APP_NAME-arm64" "$BUILD_DIR/obj/$APP_NAME-x86_64"
else
  echo "▸ 컴파일 ($HOST_ARCH, ${#SOURCES[@]}개 파일)"
  compile "$HOST_ARCH" "$APP/Contents/MacOS/$APP_NAME"
fi

# ---------- 아이콘 ----------

ICON="$BUILD_DIR/AppIcon.icns"
if [ ! -f "$ICON" ] || [ Tools/MakeIcon.swift -nt "$ICON" ]; then
  if command -v iconutil >/dev/null 2>&1; then
    echo "▸ 아이콘 생성"
    SET="$BUILD_DIR/AppIcon.iconset"
    rm -rf "$SET"; mkdir -p "$SET"
    # 인터프리터(`swift file.swift`)로 돌리면 AppKit 때문에 한참 걸린다. 한 번 컴파일해 쓴다.
    swiftc -O -sdk "$SDK" -o "$BUILD_DIR/makeicon" Tools/MakeIcon.swift \
      && "$BUILD_DIR/makeicon" "$SET" >/dev/null \
      && iconutil -c icns "$SET" -o "$ICON" || true
    rm -rf "$SET"
  fi
fi
[ -f "$ICON" ] && cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

# ---------- 서명 ----------
# 애드혹 서명. 배포용 인증서는 없지만, 서명을 해 두면 내 Mac 에서
# 실행할 때 보안 경고 없이 열리고 네트워크·카메라 권한도 정상 동작한다.

echo "▸ 서명 (ad-hoc)"
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP" >/dev/null

SIZE=$(du -sh "$APP" | cut -f1)
echo "✓ $APP ($SIZE)"
echo "  open $APP"

[ "$RUN" = 1 ] && open "$APP"
exit 0
