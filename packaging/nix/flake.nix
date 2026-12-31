{
  description = "Ardia browser and CLI";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  inputs.fenix = {
    url = "github:nix-community/fenix";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, fenix, ... }:
    let
      linuxSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      darwinSystems = [ "aarch64-darwin" ];
      eachSystem = nixpkgs.lib.genAttrs (linuxSystems ++ darwinSystems);
      package =
        system: file:
        let
          pin = builtins.fromJSON (builtins.readFile file);
        in
        nixpkgs.legacyPackages.${system}.callPackage ./package.nix {
          release = if system == "aarch64-linux" then pin.arm64 else pin;
        };
      bleedingEdgePackage =
        system:
        let
          versionLine = builtins.head (
            builtins.filter (line: nixpkgs.lib.hasPrefix "ARDIA_VERSION=" line) (
              nixpkgs.lib.splitString "\n" (builtins.readFile ../../version.env)
            )
          );
          rustToolchain = fenix.packages.${system}.fromToolchainFile {
            file = ../../rust-toolchain.toml;
            sha256 = "sha256-MFHoWVcPZKjFrLnQnodCXbUsfZcofGfo9tV9fTTvklg=";
          };
        in
        nixpkgs.legacyPackages.${system}.callPackage
          (
            if nixpkgs.lib.hasSuffix "-darwin" system then
              ./bleeding_edge/package-darwin.nix
            else
              ./bleeding_edge/package.nix
          )
          {
            src = ../../.;
            release.version = nixpkgs.lib.removePrefix "ARDIA_VERSION=" versionLine;
            rustPlatform = nixpkgs.legacyPackages.${system}.makeRustPlatform {
              cargo = rustToolchain;
              rustc = rustToolchain;
            };
          };
      packages = eachSystem (
        system:
        if nixpkgs.lib.hasSuffix "-darwin" system then
          rec {
            bleeding-edge = bleedingEdgePackage system;
            default = bleeding-edge;
          }
        else
          rec {
            ardia = package system ./stable.json;
            nightly = package system ./nightly.json;
            bleeding-edge = bleedingEdgePackage system;
            default = ardia;
          }
      );
      app = pkg: {
        type = "app";
        program = nixpkgs.lib.getExe pkg;
        inherit (pkg) meta;
      };
    in
    {
      inherit packages;

      apps = eachSystem (
        system:
        {
          default = app packages.${system}.default;
          bleeding-edge = app packages.${system}.bleeding-edge;
        }
        // nixpkgs.lib.optionalAttrs (nixpkgs.lib.hasSuffix "-linux" system) {
          nightly = app packages.${system}.nightly;
        }
      );

      checks = eachSystem (
        system:
        {
          inherit (packages.${system}) bleeding-edge;
        }
        // nixpkgs.lib.optionalAttrs (nixpkgs.lib.hasSuffix "-linux" system) {
          inherit (packages.${system}) ardia nightly;
        }
      );
      formatter = eachSystem (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
