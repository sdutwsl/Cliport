#!/usr/bin/env bash
# Build only under the project target directory. Never start the relay here.
set -euo pipefail
cd "$(dirname "$0")/../.."
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}/relay-build"
cargo install --locked --root "$PWD/target/relay" iroh-relay --version '=1.7.0' \
  --no-default-features --features server,tls-ring "$@"
