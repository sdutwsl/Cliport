#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ndk="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "$ndk" ]]; then
  ndk=$(find "${ANDROID_HOME:?Set ANDROID_HOME}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
fi
export ANDROID_NDK_HOME="$ndk"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
cargo ndk -t arm64-v8a --platform 24 -o apps/flutter/android/app/src/main/jniLibs build --locked --release -p cliport-ffi
cd apps/flutter
flutter pub get --enforce-lockfile
# Hosted runners occasionally hit Maven Central's download rate limit.
mkdir -p build
for delay in 0 25 75 180; do
  if [[ "$delay" != 0 ]]; then sleep "$delay"; fi
  if flutter build apk --release --target-platform android-arm64 --no-pub 2>&1 | tee build/android.log; then
    break
  fi
  if [[ "$delay" == 180 ]] || ! grep -Eiq 'Too Many Requests|status code (429|5[0-9]{2})|Read timed out|Connection reset' build/android.log; then
    exit 1
  fi
done
unzip -l build/app/outputs/flutter-apk/app-release.apk | grep 'lib/arm64-v8a/libcliport_ffi.so'
