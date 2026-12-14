# Cliport UI

Use Flutter 3.50.1. Run `flutter pub get --enforce-lockfile` here.

- On desktop, build the CLI with `cargo build --locked -p cliport` at the repository root. Set `CLIPORT_BIN` to its absolute path and run `flutter run -d linux`, `flutter run -d windows` or `flutter run -d macos`. The CI bundles include a sibling executable named `cliport-daemon`.
- For an Android ARM64 preview, run `scripts/build-android.sh` at the repository root with the Android SDK, NDK, cargo-ndk and Rust target `aarch64-linux-android`. Preview builds use a debug signing identity. The optional keyboard is a clipboard panel with explicit send and paste buttons. It does not process typing.
- For an unsigned iOS device build, run `scripts/build-ios.sh` on macOS with Xcode and the Rust target `aarch64-apple-ios`. To run it on a device, provision both targets and the App Group. The main app requests the multicast entitlement. A share extension stages one protected text file in the group for import on next open. Drafts more than two minutes old are discarded when read. Sharing never sends without confirmation.

To refresh bindings, use `flutter_rust_bridge_codegen generate` version 2.13.0 with cargo-expand in the repository root. Rebuild the Rust library and Flutter client together. Run `flutter analyze` and `flutter test` here to check both layout sizes.
