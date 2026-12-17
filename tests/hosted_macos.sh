#!/usr/bin/env bash
# Run the native window test inside the app, on a fresh hosted macOS account.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ "$(uname -s)" == Darwin ]]
export TEST_RUNNER_CLIPORT_DATA_DIR="$RUNNER_TEMP/cliport-window-profile"
export TEST_RUNNER_CLIPORT_BIN="$GITHUB_WORKSPACE/$DAEMON"
peer=("$TEST_RUNNER_CLIPORT_BIN" --data-dir "$TEST_RUNNER_CLIPORT_DATA_DIR")
"${peer[@]}" daemon --headless --no-mdns --name WindowTest &
child=$!
stop_peer() {
  "${peer[@]}" stop > /dev/null || kill "$child" 2>/dev/null || true
  wait "$child" || true
}
trap stop_peer EXIT
cd apps/flutter/macos
xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -derivedDataPath "$RUNNER_TEMP/cliport-window-tests" \
  -only-testing:RunnerTests/RunnerTests | tee "$RUNNER_TEMP/window-tests.log"
grep -Eq 'Executed 1 test, with 0 failures|testCloseButtonHidesAndDockRestoresTheSameWindow.*passed' \
  "$RUNNER_TEMP/window-tests.log"
"${peer[@]}" status > /dev/null
