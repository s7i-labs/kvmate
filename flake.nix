{
  description = "KVMate";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};

      # App Store Connect CLI. Not to be confused with nixpkgs' `asc`, a strategy game.
      asc = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
        pname = "app-store-connect-cli";
        version = "7.21.5";
        src = pkgs.fetchurl {
          url = "https://github.com/rorkai/App-Store-Connect-CLI/releases/download/${finalAttrs.version}/asc_${finalAttrs.version}_macOS_arm64";
          sha256 = "19c7de268c95de21244ab02f6be4d44e3afd5fa9a588d30fe7b159e6ea836a92";
        };
        dontUnpack = true;
        dontFixup = true; # keep the upstream code signature intact
        installPhase = "install -Dm755 $src $out/bin/asc";
        meta.mainProgram = "asc";
      });
    in
    {
      # NoCC: the compiler and SDKs must come from Xcode, not from nixpkgs.
      devShells.${system} = {
        default = pkgs.mkShellNoCC {
          packages = [
            asc
          ]
          ++ (with pkgs; [
            just
            python3 # kit/scan
            xcodegen
          ]);

          shellHook = ''
            # Nix's Apple SDK variables would redirect xcodebuild away from Xcode.
            unset DEVELOPER_DIR SDKROOT

            if ! /usr/bin/xcodebuild -version >/dev/null 2>&1; then
              echo "Xcode is missing or not selected: install it, then run xcode-select" >&2
            fi
          '';
        };

        # Only for `just computer`, since it's large
        computer = pkgs.mkShellNoCC { packages = [ pkgs.qemu ]; };
      };

      packages.${system}.asc = asc;

      formatter.${system} = pkgs.nixfmt;
    };
}
