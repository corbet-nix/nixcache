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
      packages = forAllSystems (
        pkgs:
        rec {
          ccch = pkgs.callPackage ./packages/ccch.nix {
            src = ccch-src;
            rev = ccch-src.shortRev or "dirty";
          };
          # An OCI image of the edge (for Kubernetes); `name`/`tag` can be overridden with
          # `.override { name = "registry.example/ccch"; }`.
          ccch-image = pkgs.callPackage ./packages/image.nix { inherit ccch; };
          sccache-corbet = pkgs.callPackage ./packages/sccache-corbet.nix {
            src = "${ccch-src}/contrib/sccache/sccache-corbet";
          };
          kache-toolchain-reset = pkgs.callPackage ./packages/kache-toolchain-reset.nix {
            src = "${ccch-src}/contrib/kache/kache-toolchain-reset";
          };
          default = ccch;
        }
        # kache (the third-party compiler cache, with our patches) is released by corbet-infra/ccch; celler (the Nix cache server, unpatched) and
        # cellertools (our cache tools) by corbet-forge/cido. All are released for x86_64 Linux only: packages/kache.nix, packages/celler.nix and
        # packages/cellertools.nix fetch the released programs by version and checksum and compile nothing.
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") (
          let
            kache = pkgs.callPackage ./packages/kache.nix { };
            celler = pkgs.callPackage ./packages/celler.nix { };
          in
          {
            inherit kache celler;
            kache-corbet = pkgs.callPackage ./packages/kache-corbet.nix {
              inherit kache;
              src = "${ccch-src}/contrib/kache/kache-corbet";
            };
            # An OCI image of the Celler server; `name`, `tag`, and `extraContents` can be overridden
            # with `.override { name = "registry.example/celler"; tag = "custom"; }`.
            celler-image = pkgs.callPackage ./packages/celler-image.nix { inherit celler; };
            cellertools = pkgs.callPackage ./packages/cellertools.nix { };
            wasm-pack-seed = pkgs.callPackage ./packages/wasm-pack-seed.nix {
              src = "${ccch-src}/contrib/wasm-pack-seed";
            };
          }
        )
      );

      # `nixcache.edges.<name>`: an edge (endpoint, uploader, play, read reports).
      # `nixcache.sweep`: the store sweeper (one per store, a timer).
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
          # Offline test of the packaged sccache-corbet wrapper against stub sccache and curl,
          # a fake compiler, and a loopback listener. No network.
          sccache-corbet =
            pkgs.runCommand "sccache-corbet-test"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  coreutils
                  diffutils
                  findutils
                  gnugrep
                  gnused
                  python3
                ];
              }
              ''
                export HOME=$TMPDIR
                mkdir work
                cp ${
                  self.packages.${pkgs.stdenv.hostPlatform.system}.sccache-corbet
                }/bin/sccache-corbet work/sccache-corbet
                cp ${ccch-src}/contrib/sccache/sccache-corbet.test.sh work/sccache-corbet.test.sh
                chmod -R u+w work
                sed -i "s|/usr/bin/env bash|${pkgs.bash}/bin/bash|" work/sccache-corbet.test.sh
                bash work/sccache-corbet.test.sh
                touch $out
              '';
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
          cellertools = self.packages.${pkgs.stdenv.hostPlatform.system}.cellertools;
          # Offline check of the Celler OCI image: default name/tag, `.override` support, and
          # built archive inspection. No network.
          celler-image =
            let
              default = self.packages.x86_64-linux.celler-image;
              overridden = default.override {
                name = "registry.example/celler";
                tag = "test";
                extraContents = [ self.packages.x86_64-linux.cellertools ];
              };
            in
            assert default.imageName == "celler";
            assert default.imageTag == self.packages.x86_64-linux.celler.version;
            assert overridden.imageName == "registry.example/celler";
            assert overridden.imageTag == "test";
            assert builtins.isString overridden.drvPath;
            pkgs.runCommand "celler-image-test"
              {
                nativeBuildInputs = with pkgs; [
                  python3
                ];
              }
              ''
                test -s ${default}
                python3 - ${default} ${self.packages.x86_64-linux.celler} ${pkgs.cacert} ${self.packages.x86_64-linux.celler.version} <<'EOF'
                import json, sys, tarfile

                tar_path, celler_out, cacert_out, version = sys.argv[1:5]
                with tarfile.open(tar_path, "r:*") as tf:
                    manifest = json.load(tf.extractfile("manifest.json"))
                    assert len(manifest) == 1, manifest
                    assert manifest[0]["RepoTags"] == [f"celler:{version}"], manifest
                    cfg = json.load(tf.extractfile(manifest[0]["Config"]))
                    c = cfg["config"]
                    assert c["Entrypoint"] == [f"{celler_out}/bin/cellerd"], c
                    assert c["User"] == "65534:65534", c
                    assert f"SSL_CERT_FILE={cacert_out}/etc/ssl/certs/ca-bundle.crt" in c["Env"], c
                EOF
                touch $out
              '';
          # Offline test of the packaged wasm-pack-seed wrapper against its upstream test suite,
          # the bundled real wasm-pack binary, and `.override { ghBase = ...; }`.
          wasm-pack-seed =
            let
              overridden = self.packages.x86_64-linux.wasm-pack-seed.override {
                ghBase = "https://mirror.example";
              };
            in
            pkgs.runCommand "wasm-pack-seed-test"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  coreutils
                  diffutils
                  findutils
                  gnugrep
                  gnused
                  gnutar
                  gzip
                  python3
                ];
              }
              ''
                export HOME=$TMPDIR
                mkdir work
                cp ${self.packages.x86_64-linux.wasm-pack-seed}/bin/wasm-pack work/wasm-pack-seed
                cp ${self.packages.x86_64-linux.wasm-pack-seed.siphash} work/siphash13.py
                cp ${ccch-src}/contrib/wasm-pack-seed/wasm-pack-seed.test.sh work/wasm-pack-seed.test.sh
                chmod -R u+w work
                sed -i "s|/usr/bin/env bash|${pkgs.bash}/bin/bash|g" work/wasm-pack-seed.test.sh
                bash work/wasm-pack-seed.test.sh

                mkdir -p "$TMPDIR/empty" "$TMPDIR/cache-real"
                real_out=$(cd "$TMPDIR/empty" && WASM_PACK_CACHE="$TMPDIR/cache-real" ${self.packages.x86_64-linux.wasm-pack-seed}/bin/wasm-pack --version)
                printf '%s\n' "$real_out" | grep -q '^wasm-pack '
                [ -z "$(find "$TMPDIR/cache-real" -mindepth 1 ! -name '.seed.lock' -print -quit)" ]

                grep -Fq 'https://mirror.example' ${overridden}/bin/wasm-pack
                touch $out
              '';
          # Offline test of the packaged kache-corbet and kache-toolchain-reset wrappers
          # against their upstream test suite. No network.
          kache-wrappers =
            pkgs.runCommand "kache-wrappers-test"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  coreutils
                  diffutils
                  findutils
                  gnugrep
                  gnused
                ];
              }
              ''
                export HOME=$TMPDIR
                mkdir work
                cp ${self.packages.x86_64-linux.kache-corbet}/bin/kache-corbet work/kache-corbet
                cp ${self.packages.x86_64-linux.kache-toolchain-reset}/bin/kache-toolchain-reset work/kache-toolchain-reset
                cp ${ccch-src}/contrib/kache/kache-wrappers.test.sh work/kache-wrappers.test.sh
                chmod -R u+w work
                sed -i "s|/usr/bin/env bash|${pkgs.bash}/bin/bash|g" work/kache-wrappers.test.sh
                grep -Fq "${self.packages.x86_64-linux.kache}/bin/kache" work/kache-corbet
                ! grep -q '^export PATH=' work/kache-corbet
                bash work/kache-wrappers.test.sh
                touch $out
              '';
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-rfc-style);
    };
}
