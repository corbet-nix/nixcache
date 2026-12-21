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

      lib = {
        mkDownloadProxy = import ./lib/download-proxy.nix;
        mkKachePolicy = import ./lib/kache-policy.nix;
        mkCacheProfile = import ./lib/ci-cache-profile.nix;
        mkKacheConfig = import ./lib/kache-config.nix;
      };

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

      systemManagerModules = {
        kacheHostPolicy = ./modules/kache-host-policy.nix;
        default = self.systemManagerModules.kacheHostPolicy;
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
          # Offline check of lib.mkDownloadProxy (fetchEnvSh sourcing under bash -e, cargoSource,
          # cargoHomeConfig with and without ccidDevProfile).
          download-proxy-eval =
            let
              fixture = {
                env = {
                  RUSTUP_DIST_SERVER = "https://rust.example.test";
                  NPM_CONFIG_REGISTRY = "https://npm.example.test/";
                  QUOTED_SAMPLE = "it's-ok";
                };
                toolEnv = {
                  TORJS_GIT_URL = "https://git.example.test/mirror/torjs.git";
                };
                cargo.registry = "sparse+https://crates.example.test/index/";
              };
              withProfile = self.lib.mkDownloadProxy {
                downloadProxy = fixture;
                ccidDevProfile = "/etc/ci/dev-profile.toml";
              };
              withoutProfile = self.lib.mkDownloadProxy {
                downloadProxy = fixture;
                sourceName = "mirror";
              };
            in
            assert withProfile.fetchEnv == (fixture.env // fixture.toolEnv);
            assert withoutProfile.env == fixture.env;
            assert withoutProfile.toolEnv == fixture.toolEnv;
            pkgs.runCommand "download-proxy-eval"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  coreutils
                  gnugrep
                ];
              }
              ''
                cp ${pkgs.writeText "fetch-env.sh" withProfile.fetchEnvSh} fetch-env.sh
                sourced=$(bash -e -c '. ./fetch-env.sh' 2>&1)
                [ -z "$sourced" ]
                if grep -Ev '^(#.*|export [A-Za-z_][A-Za-z0-9_]*=.*|true)$' fetch-env.sh >&2; then
                  exit 1
                fi
                [ "$(tail -n 1 fetch-env.sh)" = "true" ]
                bash -e -c '. ./fetch-env.sh; [ "$RUSTUP_DIST_SERVER" = "https://rust.example.test" ]'
                bash -e -c '. ./fetch-env.sh; [ "$TORJS_GIT_URL" = "https://git.example.test/mirror/torjs.git" ]'
                bash -e -c '. ./fetch-env.sh; [ "$QUOTED_SAMPLE" = "it'\'''s-ok" ]'

                cp ${pkgs.writeText "cargo-home-with.toml" withProfile.cargoHomeConfig} cargo-home-with.toml
                cp ${pkgs.writeText "cargo-home-without.toml" withoutProfile.cargoHomeConfig} cargo-home-without.toml
                cp ${pkgs.writeText "cargo-source.toml" withProfile.cargoSource} cargo-source.toml
                grep -Fq 'include = ["/etc/ci/dev-profile.toml"]' cargo-home-with.toml
                grep -Fq 'git-fetch-with-cli = true' cargo-home-with.toml
                ! grep -Fq 'include =' cargo-home-without.toml
                grep -Fq '[source.mirror]' cargo-home-without.toml
                grep -Fq 'git-fetch-with-cli = true' cargo-home-without.toml
                grep -Fq '[source.crates-io]' cargo-source.toml
                ! grep -Fq '[net]' cargo-source.toml
                touch $out
              '';
          # Offline check of lib.{mkKachePolicy,mkCacheProfile,mkKacheConfig} and (on x86_64-linux)
          # real kache binary validation of hostConfig and generated class TOML.
          kache-lib-eval =
            let
              GiB = 1024 * 1024 * 1024;
              polDefault = self.lib.mkKachePolicy { inherit (pkgs) lib; };
              polExplain = self.lib.mkKachePolicy {
                inherit (pkgs) lib;
                explainMiss = true;
              };
              profile = {
                toolchain = "1.99.1";
                env = {
                  all = {
                    CARGO_TERM_COLOR = "always";
                  };
                  ci = {
                    CARGO_INCREMENTAL = "0";
                    CI = "1";
                  };
                };
                buckets = {
                  ci = "sccache-ci";
                  work = "sccache-work";
                };
                kache = {
                  env = {
                    KACHE_FALLBACK = "sccache-corbet";
                  };
                  buckets = {
                    trusted = "kache-trusted";
                  };
                  remote_env = {
                    KACHE_S3_ENDPOINT = "https://s3.example.test";
                    KACHE_S3_REGION = "eu-example-1";
                  };
                };
                classes = {
                  workstation = {
                    ci_profile = false;
                    bucket = "work";
                    server_port = 4226;
                    kache_store = "/var/cache/kache/work";
                    kache_bucket = "trusted";
                    kache_write = true;
                    kache_profile = "writer";
                  };
                  runner = {
                    ci_profile = true;
                    incremental = true;
                    bucket = "ci";
                    server_port = 4227;
                    endpoint = "http://127.0.0.1:7090";
                    kache_store = "/var/cache/kache/runner";
                    kache_bucket = "trusted";
                    kache_prefetch = false;
                    kache_readonly = true;
                  };
                };
              };
              prof = self.lib.mkCacheProfile { inherit profile; };
              workEnv = prof.envFor "workstation";
              runnerEnv = prof.envFor "runner";
              cfgSmall = self.lib.mkKacheConfig {
                inherit pkgs profile;
                class = "workstation";
                volumeBytes = 64 * GiB;
                runtimeDir = "/run/user/1000/kache";
              };
              cfgLarge = self.lib.mkKacheConfig {
                inherit pkgs profile;
                class = "runner";
                volumeBytes = 4000 * GiB;
                fallback = "";
              };
              policyKeys = pkgs.lib.attrNames polDefault.policy;
              isX86 = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
            in
            assert polDefault.recoveryFloor (64 * GiB) == (64 * GiB) / 20;
            assert polDefault.recoveryFloor (4000 * GiB) == 100 * GiB;
            assert prof.toolchain == "1.99.1";
            assert prof.endpointFor "workstation" == "https://s3.example.test";
            assert prof.endpointFor "runner" == "http://127.0.0.1:7090";
            assert workEnv.KACHE_CORBET_WRITE == "1";
            assert !(workEnv ? KACHE_LOCAL_ONLY);
            assert runnerEnv.SCCACHE_ENDPOINT == "http://127.0.0.1:7090";
            assert runnerEnv.KACHE_REMOTE_READONLY == "1";
            assert !(runnerEnv ? CARGO_INCREMENTAL);
            assert runnerEnv.CI == "1";
            pkgs.runCommand "kache-lib-eval"
              {
                nativeBuildInputs =
                  (with pkgs; [
                    coreutils
                    gnugrep
                  ])
                  ++ pkgs.lib.optional isX86 self.packages.x86_64-linux.kache;
              }
              ''
                set -eu
                export HOME=$TMPDIR
                cp ${pkgs.writeText "host-default.toml" polDefault.hostConfig} host-default.toml
                cp ${pkgs.writeText "host-explain.toml" polExplain.hostConfig} host-explain.toml

                ! grep -Fq 'explain_miss' host-default.toml
                grep -Fxq 'explain_miss = true' host-explain.toml

                for f in ${cfgSmall} ${cfgLarge} host-default.toml host-explain.toml; do
                  ${pkgs.lib.concatMapStrings (k: ''
                    [ "$(grep -cE '^[[:space:]]*${k}[[:space:]]*=[[:space:]]*${polDefault.policy.${k}}$' "$f")" = 1 ]
                  '') policyKeys}
                done

                grep -Fxq 'fallback = "sccache-corbet"' ${cfgSmall}
                grep -Fxq 'runtime_dir = "/run/user/1000/kache"' ${cfgSmall}
                grep -Fxq 'prefetch_enabled = true' ${cfgSmall}
                grep -Fxq 'auto_recover_min_free_bytes = ${toString ((64 * GiB) / 20)}' ${cfgSmall}
                grep -Fxq 'endpoint = "https://s3.example.test"' ${cfgSmall}
                grep -Fxq 'profile = "writer"' ${cfgSmall}

                ! grep -Fq 'fallback =' ${cfgLarge}
                ! grep -Fq 'runtime_dir =' ${cfgLarge}
                grep -Fxq 'prefetch_enabled = false' ${cfgLarge}
                grep -Fxq 'auto_recover_min_free_bytes = ${toString (100 * GiB)}' ${cfgLarge}
                grep -Fxq 'endpoint = "http://127.0.0.1:7090"' ${cfgLarge}
                ! grep -Fq 'profile =' ${cfgLarge}

                ${pkgs.lib.optionalString isX86 ''
                  KACHE_CONFIG="$PWD/host-default.toml" kache config list > /dev/null
                  KACHE_CONFIG="$PWD/host-explain.toml" kache config list > /dev/null
                  KACHE_CONFIG="${cfgSmall}" kache config list > /dev/null
                  KACHE_CONFIG="${cfgLarge}" kache config list > /dev/null
                ''}
                touch $out
              '';
          # Offline check of systemManagerModules.kacheHostPolicy with nixpkgs.lib.evalModules.
          kache-host-policy-eval =
            let
              stub = {
                options.environment.etc = nixpkgs.lib.mkOption {
                  type = nixpkgs.lib.types.attrsOf (
                    nixpkgs.lib.types.submodule {
                      options.text = nixpkgs.lib.mkOption {
                        type = nixpkgs.lib.types.nullOr nixpkgs.lib.types.str;
                        default = null;
                      };
                    }
                  );
                  default = { };
                };
              };
              evalMod =
                extra:
                nixpkgs.lib.evalModules {
                  modules = [
                    stub
                    self.systemManagerModules.kacheHostPolicy
                    extra
                  ];
                };
              disabled = evalMod { };
              enabled = evalMod { nixcache.kacheHostPolicy.enable = true; };
              explain = evalMod {
                nixcache.kacheHostPolicy = {
                  enable = true;
                  explainMiss = true;
                };
              };
              expectedDefault = (self.lib.mkKachePolicy { inherit (nixpkgs) lib; }).hostConfig;
              expectedExplain =
                (self.lib.mkKachePolicy {
                  inherit (nixpkgs) lib;
                  explainMiss = true;
                }).hostConfig;
            in
            assert !(disabled.config.environment.etc ? "kache/config.toml");
            assert enabled.config.environment.etc."kache/config.toml".text == expectedDefault;
            assert explain.config.environment.etc."kache/config.toml".text == expectedExplain;
            pkgs.runCommand "kache-host-policy-eval" { } ''
              cp ${
                pkgs.writeText "enabled.toml" enabled.config.environment.etc."kache/config.toml".text
              } enabled.toml
              cp ${
                pkgs.writeText "explain.toml" explain.config.environment.etc."kache/config.toml".text
              } explain.toml
              ! grep -Fq 'explain_miss' enabled.toml
              grep -Fxq 'explain_miss = true' explain.toml
              touch $out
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
