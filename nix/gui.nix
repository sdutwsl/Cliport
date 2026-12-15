{ pkgs, cliport }:
pkgs.flutter.buildFlutterApplication {
  pname = "cliport";
  version = "0.1.0";
  src = ../apps/flutter;
  pubspecLock = pkgs.lib.importJSON ./pubspec.lock.json;
  nativeBuildInputs = [ pkgs.copyDesktopItems ];
  buildInputs = [ pkgs.gtk3 pkgs.libayatana-appindicator ];
  desktopItems = [
    (pkgs.makeDesktopItem {
      name = "dev.sdutwsl.cliport";
      desktopName = "Cliport";
      exec = "cliport-ui";
      icon = "cliport";
      comment = "Sync clipboard content with trusted devices";
      categories = [ "Utility" ];
    })
  ];
  postInstall = ''
    mv "$out/bin/cliport" "$out/bin/cliport-ui"
    install -Dm644 assets/mark.png "$out/share/icons/hicolor/128x128/apps/cliport.png"
  '';
  # Use the exact same daemon package as the CLI. Neither binary starts at build time.
  extraWrapProgramArgs = "--set CLIPORT_UI $out/bin/cliport-ui --set CLIPORT_BIN ${cliport}/bin/cliport";
  postFixup = ''
    ln -s ${cliport}/bin/cliport "$out/bin/cliport-daemon"
  '';
  meta.mainProgram = "cliport-ui";
}
