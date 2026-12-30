{
  description = "Ardia browser and CLI for Linux";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  inputs.fenix = {
    url = "github:nix-community/fenix";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, fenix, ... }:
    let
      eachSystem = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
      package =
        system: file:
        let
          pin = builtins.fromJSON (builtins.readFile file);
        in
        nixpkgs.legacyPackages.${system}.callPackage ./nix/package.nix {
          release = if system == "aarch64-linux" then pin.arm64 else pin;
        };
      bleedingEdgePackage =
        system:
        let
          versionLine = builtins.head (
            builtins.filter (line: nixpkgs.lib.hasPrefix "ARDIA_VERSION=" line) (
              nixpkgs.lib.splitString "\n" (builtins.readFile ./version.env)
            )
          );
          rustToolchain = fenix.packages.${system}.fromToolchainFile {
            file = ./rust-toolchain.toml;
            sha256 = "sha256-MFHoWVcPZKjFrLnQnodCXbUsfZcofGfo9tV9fTTvklg=";
          };
        in
        nixpkgs.legacyPackages.${system}.callPackage ./nix/bleeding_edge/package.nix {
          src = ./.;
          release.version = nixpkgs.lib.removePrefix "ARDIA_VERSION=" versionLine;
          rustPlatform = nixpkgs.legacyPackages.${system}.makeRustPlatform {
            cargo = rustToolchain;
            rustc = rustToolchain;
          };
        };
      packages = eachSystem (system: rec {
        ardia = package system ./nix/stable.json;
        nightly = package system ./nix/nightly.json;
        bleeding-edge = bleedingEdgePackage system;
        default = ardia;
      });
      app = pkg: {
        type = "app";
        program = nixpkgs.lib.getExe pkg;
        inherit (pkg) meta;
      };
    in
    {
      inherit packages;

      apps = eachSystem (system: {
        default = app packages.${system}.ardia;
        nightly = app packages.${system}.nightly;
         bleeding-edge = app packages.${system}.bleeding-edge;
      });

      checks = eachSystem (system: {
        inherit (packages.${system}) ardia nightly bleeding-edge;
      });
      formatter = eachSystem (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
