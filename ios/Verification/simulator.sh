#!/bin/bash
# Each run owns a newly created simulator. Never pick a user's booted device.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${RUNNER_TEMP:?}/native-review"
mkdir -p "$out"
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-26-")]
if not items: sys.exit("Xcode 26 requires an installed iOS 26 simulator runtime")
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])')
device=$(xcrun simctl create "LedgerReview-$RANDOM" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime")
trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device"' EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
export TZ=Asia/Shanghai
status=0
xcodebuild -quiet -project PersonalLedger.xcodeproj -scheme PersonalLedgerReview \
  -configuration Debug -destination "platform=iOS Simulator,id=$device" \
  -derivedDataPath "$out/derived" -resultBundlePath "$out/Tests.xcresult" \
  -parallel-testing-enabled NO -testLanguage zh-Hans -testRegion CN \
  COMPILER_INDEX_STORE_ENABLE=NO test || status=$?
if [[ -d "$out/Tests.xcresult" ]]; then
  xcrun xcresulttool get test-results summary --path "$out/Tests.xcresult" > "$out/summary.json" || true
  xcrun xcresulttool export attachments --path "$out/Tests.xcresult" --output-path "$out/attachments" || true
fi
if [[ "$status" -ne 0 ]]; then exit "$status"; fi
python3 Verification/check_results.py "$out"
