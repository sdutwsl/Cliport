#!/usr/bin/env bash
# Run only on an ephemeral Actions machine. No udev rules, device permission
# changes, host ADB server or physical Android devices are involved.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ -c /dev/kvm ]]
# Keep the private mktemp parent on the runner. The capability-free container
# only needs read access to its child containing the test inputs.
suite="$(mktemp -d "${RUNNER_TEMP:?}"/cliport-android.XXXXXX)/suite"
mkdir -p "$suite/sdk/system-images/android-34/google_apis"
cp tests/{hosted_android,peers,native}.py "$suite/"
cp artifacts/cliport-android-arm64-preview/app-release.apk "$suite/"
tar -xzf artifacts/cliport-linux/cliport-linux-x86_64.tar.gz -C "$suite" cliport/cliport-daemon
cp -r "${ANDROID_HOME:?}/platform-tools" "$suite/sdk/"

# Pin the exact archives verified against Google's SDK repository manifests.
fetch() {
  local archive="$1" digest="$2" destination="$3" file="$RUNNER_TEMP/${1##*/}"
  curl --fail --silent --show-error --location --retry 3 --max-time 360 \
    "https://dl.google.com/android/repository/$archive" -o "$file"
  echo "$digest  $file" | sha256sum --check
  unzip -q "$file" -d "$destination"
  rm "$file"
}
fetch emulator-linux_x64-16970787.zip a4405349d8a9c52136ab7861e5331dc40e85574bd91cb8889a298a2ff4c52e26 "$suite/sdk"
fetch sys-img/google_apis/x86_64-34_r14.zip 783a40134baf4f3012d4464fbe1571b1612a0dbd2e7a44d14bd8328923443833 \
  "$suite/sdk/system-images/android-34/google_apis"

# The test has only loopback networking. Expose the runner's Ubuntu 24.04
# runtime read-only and pass through the virtualization device to this job.
docker run --rm --network none --device /dev/kvm:/dev/kvm:rw \
  --cap-drop ALL --security-opt=no-new-privileges --shm-size 512m \
  -e GITHUB_ACTIONS -e RUNNER_ENVIRONMENT \
  -v /usr/bin:/usr/bin:ro -v /usr/lib:/usr/lib:ro -v "$suite:/suite:ro" -w /suite \
  ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a \
  /usr/bin/python3 -u hosted_android.py
