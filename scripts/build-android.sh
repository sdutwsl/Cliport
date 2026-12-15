#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ndk="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "$ndk" ]]; then
  ndk=$(find "${ANDROID_HOME:?Set ANDROID_HOME}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
fi
export ANDROID_NDK_HOME="$ndk"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
cargo ndk -t arm64-v8a --platform 24 build --locked --release -p cliport-ffi
# The CLI and relay dependencies can also emit cdylibs. They are statically
# linked into our FFI module and are not separate runtime dependencies.
libs=apps/flutter/android/app/src/main/jniLibs/arm64-v8a
mkdir -p "$libs"
cp "${CARGO_TARGET_DIR:-target}/aarch64-linux-android/release/libcliport_ffi.so" "$libs/"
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
apk=build/app/outputs/flutter-apk/app-release.apk
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:?Set ANDROID_HOME}}"
tools=$(find "$sdk/build-tools" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort -V | tail -1)
"$tools/apksigner" verify --verbose "$apk"
"$tools/zipalign" -c -P 16 4 "$apk"
"$tools/aapt2" dump xmltree "$apk" --file AndroidManifest.xml > build/manifest.txt
for symbol in android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE android.permission.POST_NOTIFICATIONS \
  android.permission.CHANGE_WIFI_MULTICAST_STATE dev.sdutwsl.cliport.SyncService android:foregroundServiceType; do
  grep -Fq "$symbol" build/manifest.txt
done
unzip -Z1 "$apk" | grep -Fx 'lib/arm64-v8a/libcliport_ffi.so'
if unzip -Z1 "$apk" | grep '^lib/' | grep -v '^lib/arm64-v8a/'; then
  echo "Unexpected ABI without a matching core" >&2
  exit 1
fi
