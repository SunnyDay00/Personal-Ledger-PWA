#!/bin/bash
# Use a disposable simulator. Never seed an existing installation.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
runtime=$(xcrun simctl list runtimes -j | python3 -c 'import sys,json; print(next((r["identifier"] for r in reversed(json.load(sys.stdin)["runtimes"]) if r["isAvailable"] and "iOS-26-" in r["identifier"]), ""))')
if [[ -z "$runtime" ]]; then
  echo 'iOS 26 Simulator runtime unavailable'
  xcrun simctl list runtimes
  exit 1
fi
device=$(xcrun simctl create LedgerMigration com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
trap 'xcrun simctl delete "$device"; rm -rf "$work"' EXIT
mkdir -p "$RUNNER_TEMP/screens"
bundle=com.personal.ledger.pwa
mkdir -p "$work/Seed/Ledger"
cp -R Ledger.xcodeproj Ledger.xcconfig "$work/Seed/"
cp -R Ledger/Assets.xcassets Tests/LegacySeed.swift "$work/Seed/Ledger/"
build() {
  xcodebuild -quiet -project "$1/Ledger.xcodeproj" -scheme Ledger -configuration Debug \
      -destination 'generic/platform=iOS Simulator' ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO -derivedDataPath "$work/$2" build
}
build "$work/Seed" LegacyBuild
build "$PWD" NativeBuild
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$work/LegacyBuild/Build/Products/Debug-iphonesimulator/Ledger.app"
xcrun simctl launch "$device" "$bundle"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
for i in {1..120}; do [[ -f "$container/Documents/seeded" || -f "$container/Documents/seed-error" ]] && break; sleep 1; done
if [[ ! -f "$container/Documents/seeded" ]]; then
  xcrun simctl io "$device" screenshot "$RUNNER_TEMP/screens/seed-failure.png"
  cat "$container/Documents/seed-error" || true
  exit 1
fi
xcrun simctl terminate "$device" "$bundle"
xcrun simctl install "$device" "$work/NativeBuild/Build/Products/Debug-iphonesimulator/Ledger.app"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
test -f "$container/Documents/seeded"
xcrun simctl launch "$device" "$bundle" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
folder="$container/Library/Application Support/NativeLedger"
for i in {1..120}; do [[ -f "$folder/ledger.json" ]] && break; sleep 1; done
sleep 4
xcrun simctl io "$device" screenshot "$RUNNER_TEMP/screens/migration.png"
python3 - "$folder" <<'PY'
import json,pathlib,sys
root=pathlib.Path(sys.argv[1])
data=json.loads((root/'ledger.json').read_text())
s=data['snapshot']
assert s['currentLedgerId']=='demo'
assert len(s['categories'])==6 and len(s['transactions'])==6
assert sum(t['amount'] for t in s['transactions'] if t['type']=='expense')==2562.5
assert data['pending']==['test-image']
assert (root/'image-test-image').read_bytes()==b'fixture'
print('Verified in-place IndexedDB migration with offline media')
PY
xcrun simctl terminate "$device" "$bundle"
xcrun simctl launch "$device" "$bundle" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
for mode in light dark; do
  xcrun simctl ui "$device" appearance "$mode"
  sleep 9
  xcrun simctl io "$device" screenshot "$RUNNER_TEMP/screens/$mode.png"
done
xcrun simctl terminate "$device" "$bundle"
