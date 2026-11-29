#!/bin/bash
# 새 버전을 GitHub 에 릴리스한다.
#
# 버전은 v3, v4, v5 … 처럼 정수 하나로 1씩 올린다 (x.y 형식은 쓰지 않는다).
# 릴리스는 항상 최신 하나만 남긴다. 새 릴리스를 만든 뒤 이전 릴리스와 그 태그를 지운다.
#
#   ./release.sh notes.md        notes.md 의 내용을 "바뀐 점" 으로 써서 릴리스
#   ./release.sh --dry-run       다음 버전 번호와 지울 릴리스만 보여 주고 끝
#
# notes.md 에는 바뀐 점 목록만 적는다. 제목과 설치 안내는 이 스크립트가 붙인다.

set -euo pipefail
cd "$(dirname "$0")"

PLIST="Resources/Info.plist"
APP="build/TeslaDashCam.app"

DRY=0
NOTES=""
for arg in "$@"; do
  case "$arg" in
    --dry-run)  DRY=1 ;;
    -h|--help)  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          NOTES="$arg" ;;
  esac
done

# ---------- 다음 버전 ----------

plist_value() {   # <key> 바로 다음 줄의 <string> 값
  grep -A1 "<key>$1</key>" "$PLIST" | sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p'
}

CURRENT=$(plist_value CFBundleShortVersionString)
if [[ "$CURRENT" =~ ^[0-9]+$ ]]; then
  NEXT=$((CURRENT + 1))
else
  NEXT=$(( ${CURRENT%%.*} + 1 ))   # 예전 x.y 형식(마지막 2.4) 다음은 앞자리+1 = v3
fi
TAG="v$NEXT"
BUILD=$(( $(plist_value CFBundleVersion) + 1 ))   # 빌드 번호는 버전과 따로, 줄지 않게 1씩

OLD_RELEASES=$(gh release list --limit 100 --json tagName -q '.[].tagName')

echo "▸ 지금 $CURRENT → 다음 $TAG (빌드 $BUILD)"
echo "▸ 지울 릴리스: $(echo $OLD_RELEASES | tr '\n' ' ')"
[ "$DRY" = 1 ] && exit 0

# ---------- 준비물 확인 ----------

[ -n "$NOTES" ] && [ -f "$NOTES" ] || { echo "바뀐 점을 적은 파일을 주세요: ./release.sh notes.md" >&2; exit 2; }
[ "$(git branch --show-current)" = main ] || { echo "main 브랜치에서만 릴리스합니다." >&2; exit 1; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "커밋하지 않은 변경이 있습니다." >&2; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG 태그가 이미 있습니다." >&2; exit 1; }

# ---------- 버전 올리기 ----------
# plutil/PlistBuddy 는 키 순서를 바꾸고 주석을 지우므로 sed 로 값만 바꾼다.
# 빌드 번호(CFBundleVersion)는 v2.4 때 이미 6 이라 버전과 맞추면 줄어든다. 따로 1씩 올린다.

set_plist() {
  sed -i '' "/<key>$1<\/key>/{n;s|<string>.*</string>|<string>$2</string>|;}" "$PLIST"
}
set_plist CFBundleShortVersionString "$NEXT"
set_plist CFBundleVersion "$BUILD"
[ "$(plist_value CFBundleShortVersionString)" = "$NEXT" ] && [ "$(plist_value CFBundleVersion)" = "$BUILD" ] \
  || { echo "Info.plist 의 버전을 바꾸지 못했습니다." >&2; git checkout -- "$PLIST"; exit 1; }

# ---------- 빌드·압축 ----------

./build.sh --clean
mkdir -p build/release
ZIP="build/release/TeslaDashCam-$TAG.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# ---------- 커밋·태그·푸시 ----------

git add "$PLIST"
git commit -q -m "$TAG

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git tag "$TAG"
git push -q origin main "$TAG"

# ---------- 릴리스 ----------

BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT
{
  echo "## 바뀐 점"
  echo
  cat "$NOTES"
  echo
  cat <<EOF
## 설치

1. 아래 **TeslaDashCam-$TAG.zip** 을 내려받아 압축을 풉니다.
2. \`TeslaDashCam.app\` 을 **응용 프로그램** 폴더로 옮깁니다.
3. 처음 열 때 "확인되지 않은 개발자" 경고가 뜨면 **시스템 설정 → 개인정보 보호 및 보안** 맨 아래의 **그래도 열기** 를 누릅니다.
   또는 터미널에서 한 번만 실행하세요.

   \`\`\`bash
   xattr -dr com.apple.quarantine /Applications/TeslaDashCam.app
   \`\`\`

애플 실리콘(M1 이상), macOS 14 이상에서 동작합니다. 개발 도구는 필요 없습니다.
EOF
} > "$BODY"

gh release create "$TAG" "$ZIP" --title "$TAG — 테슬라 대시캠 (macOS)" --notes-file "$BODY" --latest

# ---------- 이전 릴리스·태그 지우기 ----------
# 새 릴리스가 올라간 다음에만 지운다. 릴리스 없이 남은 태그도 함께 지운다.

for old in $OLD_RELEASES; do
  [ "$old" = "$TAG" ] && continue
  echo "▸ 이전 릴리스 삭제: $old"
  gh release delete "$old" --yes --cleanup-tag
done
for old in $(git ls-remote --tags origin | sed -n 's|.*refs/tags/\([^^]*\)$|\1|p'); do
  [ "$old" = "$TAG" ] && continue
  echo "▸ 남은 태그 삭제: $old"
  git push -q origin ":refs/tags/$old"
done
{ git tag -l | grep -vx "$TAG" || true; } | xargs -r git tag -d >/dev/null
find build/release -name 'TeslaDashCam-*.zip' ! -name "TeslaDashCam-$TAG.zip" -delete

echo "✓ $TAG 릴리스 완료: $(gh release view "$TAG" --json url -q .url)"

# ---------- 이 Mac 에 설치 ----------
# 방금 릴리스한 것과 같은 .app 을 응용 프로그램 폴더에 넣어 바로 쓸 수 있게 한다.

INSTALLED="/Applications/TeslaDashCam.app"
if pgrep -xq TeslaDashCam; then
  echo "▸ 실행 중인 앱 종료"
  osascript -e 'tell application id "com.teslacam.viewer" to quit' >/dev/null 2>&1 || pkill -x TeslaDashCam || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq TeslaDashCam || break; sleep 0.5; done
fi
rm -rf "$INSTALLED"
ditto "$APP" "$INSTALLED"
xattr -dr com.apple.quarantine "$INSTALLED" 2>/dev/null || true
echo "✓ $INSTALLED 에 $TAG 설치"
