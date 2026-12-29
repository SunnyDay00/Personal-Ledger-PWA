#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcodebuild -project Ledger.xcodeproj -scheme Ledger -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$work/Derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
mkdir "$work/Payload"
ditto "$work/Derived/Build/Products/Release-iphoneos/Ledger.app" "$work/Payload/Ledger.app"
app="$work/Payload/Ledger.app"
test -x "$app/Ledger"
test -s "$app/Assets.car"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.personal.ledger.pwa
test "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")" = 26.0
test ! -d "$app/public"
(cd "$work" && zip -qry native.ipa Payload)
mv "$work/native.ipa" Personal-Ledger-Native-unsigned.ipa
