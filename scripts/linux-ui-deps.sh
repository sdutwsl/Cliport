#!/usr/bin/env bash
# GitHub-hosted Ubuntu only. Extract development files into the job workspace.
set -euo pipefail
root="${RUNNER_TEMP:?}/cliport-deps"
mkdir -p "$root"/{debs/partial,lists/partial}
opts=(-o "Dir::Cache::archives=$root/debs" -o "Dir::State::lists=$root/lists" -o Debug::NoLocking=1 -o 'APT::Get::List-Cleanup=0')
apt-get "${opts[@]}" update
apt-get "${opts[@]}" -y --download-only --no-install-recommends install libayatana-appindicator3-dev libgtk-3-dev
for file in "$root"/debs/*.deb; do
  test -f "$file" && dpkg-deb -x "$file" "$root"
done
find "$root/usr" -name '*.pc' -exec sed -i "s|^prefix=/usr|prefix=$root/usr|" {} +
lib="$root/usr/lib/x86_64-linux-gnu"
echo "PKG_CONFIG_PATH=$lib/pkgconfig:$root/usr/share/pkgconfig" >> "$GITHUB_ENV"
echo "LIBRARY_PATH=$lib" >> "$GITHUB_ENV"
echo "LD_LIBRARY_PATH=$lib" >> "$GITHUB_ENV"
echo "CPATH=$root/usr/include:$root/usr/include/x86_64-linux-gnu" >> "$GITHUB_ENV"
