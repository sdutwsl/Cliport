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
flutter build apk --release --target-platform android-arm64 --no-pub
unzip -l build/app/outputs/flutter-apk/app-release.apk | grep 'lib/arm64-v8a/libcliport_ffi.so'
