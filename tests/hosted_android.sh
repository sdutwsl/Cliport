#!/usr/bin/env bash
# Run only on an ephemeral Actions machine. No udev rules, device permission
# changes, host ADB server or physical Android devices are involved.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ -c /dev/kvm ]]
suite="$(mktemp -d "${RUNNER_TEMP:?}"/cliport-android.XXXXXX)"
mkdir -p "$suite/sdk/system-images/android-34/google_apis"
cp tests/{hosted_android,peers,native}.py "$suite/"
cp artifacts/cliport-android-arm64-preview/app-release.apk "$suite/"
tar -xzf artifacts/cliport-linux/cliport-linux-x86_64.tar.gz -C "$suite" cliport/cliport-daemon
cp -r "${ANDROID_HOME:?}/platform-tools" "$suite/sdk/"

# Use the checksums from Google's Android SDK repository manifests.
fetch() {
  local archive="$1" digest="$2" destination="$3" file="$RUNNER_TEMP/${1##*/}"
  curl --fail --silent --show-error --location --retry 3 --max-time 360 \
    "https://dl.google.com/android/repository/$archive" -o "$file"
  echo "$digest  $file" | sha1sum --check
  sha256sum "$file"
  unzip -q "$file" -d "$destination"
  rm "$file"
}
fetch emulator-linux_x64-16970787.zip 5f7314368fc6c05c937f6991bb4106214dc389e7 "$suite/sdk"
fetch sys-img/google_apis/x86_64-34_r14.zip e0f6c9a0691aa27bd597d0deb1bcfdc943ac8ca7 \
  "$suite/sdk/system-images/android-34/google_apis"

# The test has only loopback networking. Expose the runner's Ubuntu 24.04
# runtime read-only and pass through the virtualization device to this job.
docker run --rm --network none --device /dev/kvm:/dev/kvm:rw \
  --cap-drop ALL --security-opt=no-new-privileges --shm-size 512m \
  -e GITHUB_ACTIONS -e RUNNER_ENVIRONMENT \
  -v /usr/bin:/usr/bin:ro -v /usr/lib:/usr/lib:ro -v "$suite:/suite:ro" -w /suite \
  ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a \
  /usr/bin/python3 -u hosted_android.py
