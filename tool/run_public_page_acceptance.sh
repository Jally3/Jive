#!/usr/bin/env bash
set -euo pipefail

# flutter test uninstalls Jive on exit; restrict this target to a test emulator.
device="${1:-emulator-5554}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
adb="$sdk/platform-tools/adb"
if [[ "$device" != emulator-* ]] || [[ "$("$adb" -s "$device" shell getprop ro.kernel.qemu | tr -d '\r')" != 1 ]]; then
  echo 'Use a dedicated Android emulator: this test removes Jive and its data.' >&2
  exit 1
fi
exec fvm flutter test --no-pub integration_test/pgyer_public_download_test.dart -d "$device"
