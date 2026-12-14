#!/usr/bin/env bash
# Render original vector sources for the native runners.
set -euo pipefail
cd "$(dirname "$0")/../apps/flutter"
render() {
  rsvg-convert -w "$1" -h "$1" assets/mark.svg -o "$2"
}
render 128 assets/mark.png
render 32 assets/tray.png
magick assets/mark.png -define icon:auto-resize=128,64,48,32,16 assets/tray.ico
cp assets/tray.ico windows/runner/resources/app_icon.ico
for size in 16 32 64 128 256 512 1024; do
  render "$size" "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$size.png"
done
for item in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  render "${item#*:}" "android/app/src/main/res/mipmap-${item%:*}/ic_launcher.png"
done
icons=ios/Runner/Assets.xcassets/AppIcon.appiconset
while read -r size file; do
  rsvg-convert -b '#083e3d' -w "$size" -h "$size" assets/mark.svg -o "$icons/$file"
done < <(jq -r '.images[] | select(.filename) | [((.size|split("x")[0]|tonumber)*(.scale|rtrimstr("x")|tonumber)),.filename] | @tsv' "$icons/Contents.json")
for item in 1: 2:@2x 3:@3x; do
  render "$(( ${item%:*} * 80 ))" "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage${item#*:}.png"
done
