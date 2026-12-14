#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export IPHONEOS_DEPLOYMENT_TARGET=15.0
cargo build --locked --release --target aarch64-apple-ios -p cliport-ffi
cd apps/flutter
flutter pub get --enforce-lockfile
flutter build ios --release --no-codesign --no-pub
test -d build/ios/iphoneos/Runner.app/PlugIns/CliportShare.appex
nm -gU build/ios/iphoneos/Runner.app/Runner > build/ios/symbols.txt
grep 'frb_pde_ffi_dispatcher_primary' build/ios/symbols.txt
