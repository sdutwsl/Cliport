{
  description = "Cliport peer-to-peer clipboard sync";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/e713fda5ec9fad59317d86214b1ee646a11896ea";
  outputs = { self, nixpkgs }:
    let
      each = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
    in {
      packages = each (system:
        let pkgs = import nixpkgs { inherit system; }; in {
          default = pkgs.rustPlatform.buildRustPackage {
            pname = "cliport";
            version = "0.1.0";
            src = pkgs.lib.cleanSourceWith {
              src = ./.;
              filter = path: type:
                let rel = pkgs.lib.removePrefix ((toString ./.) + "/") (toString path); in
                builtins.elem rel [ "Cargo.lock" "Cargo.toml" "apps" ]
                  || pkgs.lib.hasPrefix "crates" rel || pkgs.lib.hasPrefix "apps/cli" rel;
            };
            cargoLock.lockFile = ./Cargo.lock;
            nativeBuildInputs = [ pkgs.protobuf pkgs.pkg-config ];
            buildInputs = [ pkgs.sqlite ];
            cargoBuildFlags = [ "-p" "cliport" ];
            cargoTestFlags = [ "-p" "cliport-protocol" "-p" "cliport-desktop" ];
            meta.mainProgram = "cliport";
          };
        } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          gui = import ./nix/gui.nix { inherit pkgs; cliport = self.packages.${system}.default; };
          gnome = import ./nix/gnome.nix { inherit pkgs; cliport = self.packages.${system}.default; };
        });
      devShells = each (system:
        let
          pkgs = import nixpkgs { inherit system; };
          tools = with pkgs; [ cargo rustc rustfmt clippy protobuf pkg-config cmake actionlint cargo-expand sqlite python3 ];
        in {
          default = pkgs.mkShell {
            # A private software renderer for bundle.py on non-NixOS runners.
            CLIPORT_TEST_MESA = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux "${pkgs.mesa}";
            packages = tools ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux (with pkgs; [
              xorg-server xclip wl-clipboard sway-unwrapped gjs libx11 dbus glib
            ]);
          };
          ui = pkgs.mkShell {
            packages = tools ++ [ pkgs.flutter ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux (with pkgs; [
              ninja clang gtk3 libayatana-appindicator
            ]);
          };
        } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          hap = pkgs.mkShell {
            packages = with pkgs; [ qemu-user python3 sway-unwrapped wl-clipboard ];
            CLIPORT_ARM64_LOADER = "${nixpkgs.legacyPackages.aarch64-linux.musl.out}/lib/ld-musl-aarch64.so.1";
          };
        });
    };
}
