#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
app="$HOME/Applications/Inbox Desk.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

SWIFT_FILES=($(find macos/desk -name '*.swift' | sort))

xcrun swiftc -O -parse-as-library -target arm64-apple-macos13.0 \
  -framework AppKit \
  -framework SwiftUI \
  -framework Foundation \
  -framework QuickLookUI \
  -framework UniformTypeIdentifiers \
  -framework WebKit \
  "${SWIFT_FILES[@]}" \
  -o "$contents/MacOS/InboxDesk"

cp macos/desk/Resources/DeskMark.png "$contents/Resources/"
cp macos/Info.plist "$contents/Info.plist"
for key in CFBundleName CFBundleDisplayName; do plutil -replace "$key" -string "Inbox Desk" "$contents/Info.plist"; done
plutil -replace CFBundleExecutable -string InboxDesk "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.seungbeen.inbox-desk "$contents/Info.plist"
icon="$HOME/Applications/Kakao Inbox.app/Contents/Resources/AppIcon.icns"
if [[ -f "$icon" ]]; then cp "$icon" "$contents/Resources/"; fi
# Developer ID 로 서명해야 재빌드해도 다운로드 폴더 접근 권한이 유지된다 (ad-hoc 서명은 빌드마다 권한이 날아감)
IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --deep --timestamp=none --sign "$IDENTITY" "$app"
else
  echo "Developer ID 인증서가 없어 임시 서명으로 대신함 (재빌드마다 폴더 권한을 다시 물을 수 있음)" >&2
  codesign --force --deep --sign - "$app"
fi
codesign --verify --strict "$app"
