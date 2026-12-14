#!/bin/zsh
# 인박스 모바일을 TestFlight 로 올린다 (개인 계정 Team 9Q26686S8R 전용)
# 사용: STORE_PROFILE="Inbox Mobile Store MMDDHHMM" scripts/ios-testflight.sh
# - 서명 프로필은 App Store Connect API 로 미리 만들어 ~/Library/Developer/Xcode/UserData/Provisioning Profiles 에 둔다
# - 업로드 키는 개인 계정 키(발급자 f8a8b51b…)만 쓴다. 클라 계정 키(63a57e9b…)를 쓰면 남의 계정에 올라가니 절대 금지
set -eu
cd "$(dirname "$0")/.."
: "${STORE_PROFILE:?STORE_PROFILE 필요 (배포 프로필 이름)}"
# 커밋 안 된 코드가 같은 빌드 번호로 올라가지 않게 ios 아래 변경이 있으면 멈춘다
git diff --quiet HEAD -- ios || { echo "ios 아래 커밋 안 된 변경이 있어요"; exit 1; }
ISSUER="f8a8b51b-e563-4cc0-a0e7-91f387396c25"
KEY_FILE=$(ls "$HOME"/.appstoreconnect/private_keys/AuthKey_NWM*.p8 | head -1)
KEY_ID=$(basename "$KEY_FILE" .p8 | sed 's/^AuthKey_//')

# 빌드 번호는 업로드마다 올라가야 한다: 커밋 수를 쓴다
BUILD=$(git rev-list --count HEAD)

# 같은 이름의 배포 인증서가 여러 개라 이름으로 고르면 프로필과 안 맞는 걸 집는다 → 프로필에 든 인증서 지문을 쓴다
PROFILE_FILE=$(/usr/bin/grep -alr "$STORE_PROFILE" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" | head -1)
SIGN_ID=$(security cms -D -i "$PROFILE_FILE" | python3 -c "import plistlib,sys,hashlib; print(hashlib.sha1(plistlib.loads(sys.stdin.buffer.read())['DeveloperCertificates'][0]).hexdigest().upper())")
(cd ios && xcodegen generate)
rm -rf ios/build/InboxMobile.xcarchive ios/build/export
xcodebuild archive -project ios/InboxMobile.xcodeproj -scheme InboxMobile -configuration Release \
  -destination 'generic/platform=iOS' -archivePath ios/build/InboxMobile.xcarchive \
  CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGN_ID" \
  PROVISIONING_PROFILE_SPECIFIER="$STORE_PROFILE"

sed -e "s/__STORE_PROFILE__/$STORE_PROFILE/" -e "s/__SIGN_ID__/$SIGN_ID/" ios/ExportOptions.plist > ios/build/ExportOptions.resolved.plist
xcodebuild -exportArchive -archivePath ios/build/InboxMobile.xcarchive \
  -exportOptionsPlist ios/build/ExportOptions.resolved.plist -exportPath ios/build/export

xcrun altool --upload-app --type ios -f ios/build/export/InboxMobile.ipa \
  --apiKey "$KEY_ID" --apiIssuer "$ISSUER"
echo "업로드 끝 (빌드 $BUILD). App Store Connect 처리에 10~30분 걸림"
