# SPDX-License-Identifier: MIT OR Apache-2.0
{
  description = "nixcache - deploy ccch, the cache edge: one S3 store, hot copies per site, one eviction play";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # The edge's source, locked here and only here: the package below builds exactly this revision
    # from its committed Cargo.lock. Not a flake (the crate has none); it moves with
    # `nix flake update ccch-src`.
    ccch-src = {
      url = "git+https://git.corbet.ch/corbet-infra/ccch.git";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      ccch-src,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: rec {
        ccch = pkgs.callPackage ./packages/ccch.nix {
          src = ccch-src;
          rev = ccch-src.shortRev or "dirty";
        };
        # An OCI image of the edge (for Kubernetes); `name`/`tag` can be overridden with
        # `.override { name = "registry.example/ccch"; }`.
        ccch-image = pkgs.callPackage ./packages/image.nix { inherit ccch; };
        default = ccch;
      }
      # kache (the third-party compiler cache, with our patches) and celler (the Nix cache server, unpatched) are released for
      # x86_64 Linux only: packages/kache.nix and packages/celler.nix fetch the released programs of corbet-infra/ccch by
      # version and checksum and compile nothing.
      // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        kache = pkgs.callPackage ./packages/kache.nix { };
        celler = pkgs.callPackage ./packages/celler.nix { };
      });

      # `services.ccch.edges.<name>`: an edge (endpoint, uploader, play, read reports).
      # `services.ccch.sweep`: the store sweeper (one per store, a timer).
      nixosModules = {
        edge = import ./modules/edge.nix self;
        sweep = import ./modules/sweep.nix self;
        default = {
          imports = [
            self.nixosModules.edge
            self.nixosModules.sweep
          ];
        };
      };

      checks = forAllSystems (
        pkgs:
        let
          eval = nixpkgs.lib.nixosSystem {
            inherit (pkgs.stdenv.hostPlatform) system;
            modules = [
              self.nixosModules.default
              ./examples/nixos.nix
              {
                boot.loader.grub.enable = false;
                fileSystems."/" = {
                  device = "none";
                  fsType = "tmpfs";
                };
                system.stateVersion = "26.05";
              }
            ];
          };
          svc = eval.config.systemd.services;
        in
        {
          ccch = self.packages.${pkgs.stdenv.hostPlatform.system}.ccch;
          # The example evaluates and renders a unit per edge plus the sweeper and its timer.
          module-eval = pkgs.runCommand "nixcache-module-eval" { } ''
            echo ${svc."ccch-site".serviceConfig.ExecStart} > $out
            echo ${svc."ccch-sweep".serviceConfig.ExecStart} >> $out
            echo ${eval.config.systemd.timers."ccch-sweep".timerConfig.OnCalendar} >> $out
          '';
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
          kache = self.packages.${pkgs.stdenv.hostPlatform.system}.kache;
          celler = self.packages.${pkgs.stdenv.hostPlatform.system}.celler;
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-rfc-style);
    };
}
