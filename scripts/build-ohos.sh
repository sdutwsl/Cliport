#!/usr/bin/env bash
# Use Huawei's installed command line tools. Do not sign, install, or change the device.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/ohos-rust.sh aarch64
(
  cd apps/ohos
  ohpm install --all
  hvigorw --mode module -p module=entry@default -p product=default -p buildMode=release assembleHap --no-daemon
)
python3 scripts/check-hap.py apps/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap
