#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${RUNNER_TEMP:?}/native-device"
mkdir -p "$out/Payload"
xcodebuild -quiet -project PersonalLedger.xcodeproj -scheme PersonalLedger \
  -configuration Release -derivedDataPath "$out/derived" -destination 'generic/platform=iOS' \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO build
cd "$out"
app=Payload/PersonalLedger.app
ditto derived/Build/Products/Release-iphoneos/PersonalLedger.app "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.personal.ledger.pwa
test "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")" = 26.0
test -f "$app/PersonalLedger"
test ! -e "$app/public"
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
test -z "$(find "$app" \( -name '*.xctest' -o -name 'HomeReview.json' -o -iname '*capacitor*' -o -iname '*.js' -o -iname '*.html' \) -print)"
if otool -L "$app/PersonalLedger" | grep -q 'WebKit.framework'; then
  echo '原生启动不应依赖 WebKit'
  exit 1
fi
for asset in Schema.sql Lucide.json CategoryIcons.json; do
  test -n "$(find "$app" -name "$asset" -print -quit)"
done
/usr/bin/zip -qry PersonalLedger-iOS26-unsigned.ipa Payload
/usr/bin/unzip -tq PersonalLedger-iOS26-unsigned.ipa
