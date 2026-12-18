#!/usr/bin/env bash
# GitHub-hosted Ubuntu only. Extract development files into the job workspace.
set -euo pipefail
root="${RUNNER_TEMP:?}/cliport-deps"
mkdir -p "$root"/{debs/partial,lists/partial}
# Use only Ubuntu's signed archive. Other runner repositories may be offline.
sources=/etc/apt/sources.list.d/ubuntu.sources
if [[ ! -r "$sources" ]]; then sources=/etc/apt/sources.list; fi
opts=(-o "Dir::Cache::archives=$root/debs" -o "Dir::State::lists=$root/lists"
      -o "Dir::Etc::sourcelist=$sources" -o Dir::Etc::sourceparts=-
      -o Debug::NoLocking=1 -o APT::Get::List-Cleanup=0 -o Acquire::Retries=3)
apt-get "${opts[@]}" update
apt-get "${opts[@]}" -y --download-only --no-install-recommends install \
  libayatana-appindicator3-dev libgtk-3-dev libegl-mesa0 libgl1-mesa-dri xclip
for file in "$root"/debs/*.deb; do
  test -f "$file" && dpkg-deb -x "$file" "$root"
done
echo "$root/usr/bin" >> "$GITHUB_PATH"
# Some .pc files use absolute includedir/libdir or compiler flags and bypass prefix.
find "$root/usr" -type f -name '*.pc' -exec sed -i "s|/usr|$root/usr|g" {} +
lib="$root/usr/lib/x86_64-linux-gnu"
# The hosted image already has the versioned GTK runtime. apt only downloaded
# the development symlinks, which would dangle inside this private extraction.
for link in "$lib"/*.so; do
  if [[ -L "$link" && ! -e "$link" ]]; then
    runtime="/usr/lib/x86_64-linux-gnu/$(basename "$(readlink "$link")")"
    if [[ -e "$runtime" ]]; then ln -sfn "$runtime" "$link"; fi
  fi
done
export PKG_CONFIG_PATH="$lib/pkgconfig:$root/usr/share/pkgconfig"
flags=$(pkg-config --cflags-only-I gtk+-3.0 ayatana-appindicator3-0.1)
for flag in $flags; do
  if ! test -d "${flag#-I}"; then
    echo "Missing include directory $flag" >&2
    exit 1
  fi
done
# Check that every development library resolves before starting the Flutter build.
read -ra libs <<< "$(pkg-config --libs gtk+-3.0 ayatana-appindicator3-0.1)"
printf 'int main() {return 0;}\n' | clang++ -x c++ - -Wl,-rpath-link,"$lib" "${libs[@]}" -o "$root/probe"
{
  echo "LDFLAGS=-L$lib -Wl,-rpath-link,$lib"
  echo "PKG_CONFIG_PATH=$PKG_CONFIG_PATH"
  echo "LIBRARY_PATH=$lib"
  echo "LD_LIBRARY_PATH=$lib"
  # GLVND discovers Mesa via a vendor manifest, even with a software X11 display.
  echo "__EGL_VENDOR_LIBRARY_DIRS=$root/usr/share/glvnd/egl_vendor.d:/usr/share/glvnd/egl_vendor.d"
  echo "LIBGL_DRIVERS_PATH=$lib/dri:/usr/lib/x86_64-linux-gnu/dri"
  echo "CPATH=$root/usr/include:$root/usr/include/x86_64-linux-gnu"
} >> "$GITHUB_ENV"
