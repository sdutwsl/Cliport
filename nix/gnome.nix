{ pkgs, cliport }:
let
  uuid = "cliport@sdutwsl.github.io";
in pkgs.runCommand "cliport-gnome-0.1.0" { passthru.extensionUuid = uuid; } ''
  dest="$out/share/gnome-shell/extensions/${uuid}"
  mkdir -p "$dest"
  install -m 0644 ${../apps/gnome}/${uuid}/* "$dest"
  substituteInPlace "$dest/extension.js" \
    --replace-fail "GLib.find_program_in_path('cliport-daemon')" "'${cliport}/bin/cliport'"
''
