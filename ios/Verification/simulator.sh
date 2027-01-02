#!/bin/bash
# Each run owns a newly created simulator. Never use an existing installation.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${RUNNER_TEMP:?}/native-review"
mkdir -p "$out"
prepare() {
  local runtime
  runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-26-")]
if not items: sys.exit("Xcode 26 requires an installed iOS 26 simulator runtime")
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])')
  test ! -e "$out/device"
  xcrun simctl create "LedgerReview-$RANDOM" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime" > "$out/device"
}
device_id() {
  local device
  device=$(cat "$out/device")
  [[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]] || return 1
  echo "$device"
}
compile_tests() {
  xcodebuild -project PersonalLedger.xcodeproj -scheme PersonalLedgerReview \
    -configuration Debug -destination "platform=iOS Simulator,id=$(device_id)" \
    -derivedDataPath "$out/derived" COMPILER_INDEX_STORE_ENABLE=NO build-for-testing \
    2>&1 | tee "$out/build.log" | grep -E '^(SwiftCompile|SwiftEmitModule|Ld |\*\*)|error:|warning:|failed|fatal|crash|\.swift:[0-9]+:'
}
run_tests() {
  export TZ=Asia/Shanghai
  xcodebuild -project PersonalLedger.xcodeproj -scheme PersonalLedgerReview \
    -configuration Debug -destination "platform=iOS Simulator,id=$(device_id)" \
    -derivedDataPath "$out/derived" -resultBundlePath "$out/Tests.xcresult" \
    -parallel-testing-enabled NO -testLanguage zh-Hans -testRegion CN \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
    COMPILER_INDEX_STORE_ENABLE=NO test-without-building
}
export_results() {
  xcrun xcresulttool get test-results summary --path "$out/Tests.xcresult" > "$out/summary.json"
  xcrun xcresulttool export attachments --path "$out/Tests.xcresult" --output-path "$out/attachments"
  python3 Verification/check_results.py "$out"
}
cleanup() {
  local device
  test -s "$out/device" || return 0
  device=$(device_id) || return 1
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
  xcrun simctl delete "$device"
  mv "$out/device" "$out/retired-device"
}
case "${1:-all}" in
  prepare) prepare ;;
  compile) compile_tests ;;
  test) run_tests ;;
  export) export_results ;;
  cleanup) cleanup ;;
  all)
    prepare
    trap cleanup EXIT
    compile_tests
    result=0
    run_tests || result=$?
    export_results
    exit "$result"
    ;;
  *) exit 2 ;;
esac
