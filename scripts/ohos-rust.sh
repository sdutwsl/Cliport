#!/usr/bin/env bash
# Build Cliport with only project-local wrappers. No changes to Cargo's global config.
set -euo pipefail
cd "$(dirname "$0")/.."
native="${OHOS_NATIVE_HOME:-${DEVECO_SDK_HOME:?Set DEVECO_SDK_HOME or OHOS_NATIVE_HOME}/default/openharmony/native}"
arch=${1:-aarch64}
shift || true
case "$arch" in
  aarch64) abi=arm64-v8a ;;
  x86_64) abi=x86_64 ;;
  *) echo "Expected aarch64 or x86_64" >&2; exit 2 ;;
esac
target="$arch-unknown-linux-ohos"
prefix="${target//-/_}"
tools="$PWD/target/ohos-tools/$arch"
mkdir -p "$tools"
for driver in clang clang++; do
  cat > "$tools/$driver" <<WRAPPER
#!/usr/bin/env bash
exec "$native/llvm/bin/$driver" --target=$arch-linux-ohos --sysroot="$native/sysroot" -D__MUSL__ "\$@"
WRAPPER
  chmod +x "$tools/$driver"
done
export "CC_${prefix}=$tools/clang" "CXX_${prefix}=$tools/clang++" "AR_${prefix}=$native/llvm/bin/llvm-ar"
export "CARGO_TARGET_${prefix^^}_LINKER=$tools/clang"
if (( $# )); then
  cargo "$@" --target "$target"
else
  cargo build --locked --release -p cliport-ffi --target "$target"
  out=apps/ohos/entry/libs/$abi
  mkdir -p "$out"
  cp "target/$target/release/libcliport_ffi.so" "$out/"
fi
