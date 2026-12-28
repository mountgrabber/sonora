{
  description = "A native, familiar music streaming client — Yandex Music fork";

  # CI builds the upstream branches and pushes the result here, so the package downloads
  # instead of compiling when the dependency set matches upstream.
  nixConfig = {
    extra-substituters = [ "https://sonora.cachix.org" ];
    extra-trusted-public-keys = [
      "sonora.cachix.org-1:qbPeDsvZPbwUWHpQS5Oe0bjz5oHAVscHem+MCzwrc9Q="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    flake-parts.url = "github:hercules-ci/flake-parts";

    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    crane.url = "github:ipetkov/crane";

    # The patched sonora-core fork (crates/yandex). Relative `path:` inputs cannot reach a
    # sibling checkout, so the fork names it by its local git branch; point it elsewhere with
    # `--override-input sonora-core git+file:///path/to/sonora-core?ref=feat/yandex` (or
    # `path:/path/to/sonora-core`).
    sonora-core = {
      url = "git+file:///Users/coconut/Projects/sonora-integration/sonora-core?ref=feat/yandex";
      flake = false;
    };
  };

  outputs =
    inputs@{ self, flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];

      imports = [ ./nix/sonora-module.nix ];

      flake = {
        overlays.default = final: _prev: {
          sonora = self.packages.${final.stdenv.hostPlatform.system}.default;
        };

        homeManagerModules = {
          default =
            { pkgs, lib, ... }:
            {
              imports = [ ./packaging/nix/home-manager.nix ];
              programs.sonora.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.default;
            };
          sonora = self.homeManagerModules.default;
        };
        homeModules = self.homeManagerModules;

        nixosModules = {
          default =
            { pkgs, lib, ... }:
            {
              imports = [ ./packaging/nix/nixos.nix ];
              programs.sonora.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.default;
            };
          sonora = self.nixosModules.default;
        };
      };
    };
}
