# SPDX-License-Identifier: MIT OR Apache-2.0
{
  description = "nixcache - deploy ccch, the cache edge: one S3 store, hot copies per site, one eviction play";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Supplies only the uncompiled ccch/contrib/ shell wrappers (`sccache-corbet`, `kache-corbet`,
    # `kache-toolchain-reset`, `wasm-pack-seed`) and their test scripts. `ccch` itself is fetched
    # as a published binary release. Not a flake; it moves with `nix flake update ccch-src`.
    ccch-src = {
      url = "git+https://git.corbet.ch/corbet-forge/cido.git";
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
        {
          sccache-corbet = pkgs.callPackage ./packages/sccache-corbet.nix {
            src = "${ccch-src}/ccch/contrib/sccache/sccache-corbet";
          };
          kache-toolchain-reset = pkgs.callPackage ./packages/kache-toolchain-reset.nix {
            src = "${ccch-src}/ccch/contrib/kache/kache-toolchain-reset";
          };
        }
        # `ccch`, `kache` (the third-party compiler cache, with our patches), `celler` (the Nix cache server, unpatched) and `cellertools` (our cache
        # tools) are released by corbet-forge/cido. All four are released for x86_64-linux only and fetched by version and checksum (nothing is compiled here).
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") (
          let
            ccch = pkgs.callPackage ./packages/ccch.nix { };
            kache = pkgs.callPackage ./packages/kache.nix { };
            celler = pkgs.callPackage ./packages/celler.nix { };
            cellertools = pkgs.callPackage ./packages/cellertools.nix { };
          in
          {
            inherit
              ccch
              kache
              celler
              cellertools
              ;
            # An OCI image of the edge (for Kubernetes); `name`/`tag` can be overridden with
            # `.override { name = "registry.example/ccch"; }`.
            ccch-image = pkgs.callPackage ./packages/image.nix { inherit ccch; };
            default = ccch;
            kache-corbet = pkgs.callPackage ./packages/kache-corbet.nix {
              inherit kache;
              src = "${ccch-src}/ccch/contrib/kache/kache-corbet";
            };
            # An OCI image of the Celler server; `name`, `tag`, and `extraContents` can be overridden
            # with `.override { name = "registry.example/celler"; tag = "custom"; }`.
            celler-image = pkgs.callPackage ./packages/celler-image.nix { inherit celler; };
            # An OCI image of the released cellertools program; `name`/`tag` can be overridden with
            # `.override { name = "registry.example/cellertools"; tag = "custom"; }`.
            cellertools-image = pkgs.callPackage ./packages/cellertools-image.nix { inherit cellertools; };
            wasm-pack-seed = pkgs.callPackage ./packages/wasm-pack-seed.nix {
              src = "${ccch-src}/ccch/contrib/wasm-pack-seed";
            };
          }
        )
      );

      overlays.default =
        _final: prev:
        let
          sys = prev.stdenv.hostPlatform.system;
          pkgSet = self.packages.${sys} or { };
        in
        nixpkgs.lib.optionalAttrs (pkgSet ? sccache-corbet) {
          inherit (pkgSet) sccache-corbet kache-toolchain-reset;
        }
        // nixpkgs.lib.optionalAttrs (pkgSet ? ccch) {
          inherit (pkgSet)
            ccch
            kache
            celler
            cellertools
            cellertools-image
            kache-corbet
            wasm-pack-seed
            ;
        };

      lib = {
        mkDownloadProxy = import ./lib/download-proxy.nix;
        mkKachePolicy = import ./lib/kache-policy.nix;
        mkCacheProfile = import ./lib/ci-cache-profile.nix;
        mkKacheConfig = import ./lib/kache-config.nix;
        mkCacheFront = import ./lib/cache-front.nix;
      };

      # `nixcache.edges.<name>`: an edge (endpoint, uploader, play, read reports).
      # `nixcache.sweep`: the store sweeper (one per store, a timer).
      # `nixcache.celler`: Celler Nix binary cache server, looping GC, and bootstrap reconciler.
      nixosModules = {
        edge = import ./modules/edge.nix self;
        sweep = import ./modules/sweep.nix self;
        celler = import ./modules/celler.nix self;
        default = {
          imports = [
            self.nixosModules.edge
            self.nixosModules.sweep
            self.nixosModules.celler
          ];
        };
      };

      systemManagerModules = {
        kacheHostPolicy = ./modules/kache-host-policy.nix;
        nixCache = ./modules/nix-cache.nix;
        pacmanCache = ./modules/pacman-cache.nix;
        default = {
          imports = [
            self.systemManagerModules.kacheHostPolicy
            self.systemManagerModules.nixCache
            self.systemManagerModules.pacmanCache
          ];
        };
      };

      checks = forAllSystems (
        pkgs:
        {
          # Offline check that overlays.default exposes the expected packages per system.
          overlay-eval =
            let
              overlaid = pkgs.extend self.overlays.default;
              isX86 = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
            in
            assert overlaid ? sccache-corbet && builtins.isString overlaid.sccache-corbet.drvPath;
            assert overlaid ? kache-toolchain-reset && builtins.isString overlaid.kache-toolchain-reset.drvPath;
            assert
              !isX86
              || (
                overlaid ? ccch
                && overlaid ? kache
                && overlaid ? celler
                && overlaid ? cellertools
                && overlaid ? kache-corbet
                && overlaid ? wasm-pack-seed
                && builtins.isString overlaid.ccch.drvPath
                && builtins.isString overlaid.kache.drvPath
                && builtins.isString overlaid.celler.drvPath
                && builtins.isString overlaid.cellertools.drvPath
                && builtins.isString overlaid.kache-corbet.drvPath
                && builtins.isString overlaid.wasm-pack-seed.drvPath
              );
            pkgs.runCommand "overlay-eval" { } "touch $out";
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
                cp ${ccch-src}/ccch/contrib/sccache/sccache-corbet.test.sh work/sccache-corbet.test.sh
                chmod -R u+w work
                sed -i "s|/usr/bin/env bash|${pkgs.bash}/bin/bash|" work/sccache-corbet.test.sh
                bash work/sccache-corbet.test.sh
                touch $out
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
          # Offline check of systemManagerModules.nixCache with nixpkgs.lib.evalModules.
          nix-cache-eval =
            let
              lib = nixpkgs.lib;
              stub = {
                options.environment.etc = lib.mkOption {
                  type = lib.types.attrsOf (
                    lib.types.submodule {
                      options.text = lib.mkOption {
                        type = lib.types.nullOr lib.types.str;
                        default = null;
                      };
                      options.replaceExisting = lib.mkOption {
                        type = lib.types.bool;
                        default = false;
                      };
                    }
                  );
                  default = { };
                };
              };
              evalMod =
                extra:
                lib.evalModules {
                  modules = [
                    stub
                    self.systemManagerModules.nixCache
                    extra
                  ];
                };
              disabled = evalMod { };
              enabled = evalMod {
                nixcache.nixCache = {
                  enable = true;
                  substituters = [
                    "https://cache.example.test"
                    "https://cache.example.test"
                    "https://mirror.example.test"
                  ];
                  trustedPublicKeys = [
                    "cache.example.test-1:AAA="
                    "cache.example.test-1:AAA="
                  ];
                  connectTimeout = 10;
                };
              };
              text = enabled.config.environment.etc."nix/nix.custom.conf".text;
            in
            assert !(disabled.config.environment.etc ? "nix/nix.custom.conf");
            assert enabled.config.environment.etc."nix/nix.custom.conf".replaceExisting == true;
            assert lib.hasInfix "extra-experimental-features = nix-command flakes\n" text;
            assert lib.hasInfix "extra-substituters = https://cache.example.test https://mirror.example.test\n"
              text;
            assert lib.hasInfix "extra-trusted-public-keys = cache.example.test-1:AAA=\n" text;
            assert lib.hasInfix "connect-timeout = 10\n" text;
            assert lib.hasInfix "# Managed by nixcache systemManagerModules.nixCache.\n" text;
            pkgs.runCommand "nix-cache-eval" { } ''
              cp ${pkgs.writeText "nix-custom.conf" text} nix-custom.conf
              grep -Fxq 'extra-experimental-features = nix-command flakes' nix-custom.conf
              grep -Fxq 'extra-substituters = https://cache.example.test https://mirror.example.test' nix-custom.conf
              grep -Fxq 'connect-timeout = 10' nix-custom.conf
              touch $out
            '';
          # Offline check of systemManagerModules.pacmanCache with nixpkgs.lib.evalModules.
          pacman-cache-eval =
            let
              lib = nixpkgs.lib;
              # The minimal schema: only environment.etc, like a system-manager
              # caller that declares neither `systemd.maskedUnits` nor `assertions`.
              stub = {
                options.environment.etc = lib.mkOption {
                  type = lib.types.attrsOf (
                    lib.types.submodule {
                      options.text = lib.mkOption {
                        type = lib.types.nullOr lib.types.str;
                        default = null;
                      };
                      options.replaceExisting = lib.mkOption {
                        type = lib.types.bool;
                        default = false;
                      };
                    }
                  );
                  default = { };
                };
              };
              # The full schema adds the two options system-manager declares.
              fullStub = {
                imports = [ stub ];
                options.systemd.maskedUnits = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                options.assertions = lib.mkOption {
                  type = lib.types.listOf (
                    lib.types.submodule {
                      options.assertion = lib.mkOption { type = lib.types.bool; };
                      options.message = lib.mkOption { type = lib.types.str; };
                    }
                  );
                  default = [ ];
                };
              };
              evalWith =
                schema: extra:
                lib.evalModules {
                  modules = [
                    schema
                    self.systemManagerModules.pacmanCache
                    extra
                  ];
                };
              # A schema with `assertions` but no `systemd.maskedUnits`.
              assertStub = {
                imports = [ stub ];
                options.assertions = fullStub.options.assertions;
              };
              evalMod = evalWith fullStub;
              evalAssertOnly = evalWith assertStub;
              # Fails (throws) exactly when an assertion is false.
              assertsOnWith =
                evalFn: extra:
                builtins.tryEval (
                  lib.asserts.assertMsg
                    (builtins.all (a: a.assertion) (evalFn extra).config.assertions)
                    (lib.concatMapStringsSep "; " (a: a.message) (evalFn extra).config.assertions)
                );
              assertsOn = assertsOnWith evalMod;
              mirrorlists = {
                mirrorlist = {
                  proxyTail = "/$repo/os/$arch";
                  fallbackUrl = "https://geo.mirror.example.test/$repo/os/$arch";
                  comment = "# Arch mirrorlist via caching proxy";
                };
                cachyos-mirrorlist = {
                  proxyTail = "/cachyos/$repo/$arch/$pkgver";
                  fallbackUrl = "https://mirror.example.test/cachyos/$repo/$arch/$pkgver";
                };
              };
              disabled = evalMod { };
              disabledMinimal = evalWith stub { };
              enabled = evalMod {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "http://arch.cache.example.test";
                  inherit mirrorlists;
                  dropLocalCache = true;
                  maskTimers = [ "cachyos-rate-mirrors.timer" ];
                };
              };
              # Enabled with nothing masked evaluates on the minimal schema.
              noDrop = evalWith stub {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "http://arch.cache.example.test";
                  inherit mirrorlists;
                  dropLocalCache = false;
                  maskTimers = [ ];
                };
              };
              defaultEval = lib.evalModules {
                modules = [
                  fullStub
                  self.systemManagerModules.default
                ];
              };
              defaultMinimalEval = lib.evalModules {
                modules = [
                  stub
                  self.systemManagerModules.default
                ];
              };
              etc = enabled.config.environment.etc;
              expectedMirrorlist = ''
                # Arch mirrorlist via caching proxy
                Server = http://arch.cache.example.test/$repo/os/$arch
                Server = https://geo.mirror.example.test/$repo/os/$arch
              '';
              expectedCachyos = ''
                Server = http://arch.cache.example.test/cachyos/$repo/$arch/$pkgver
                Server = https://mirror.example.test/cachyos/$repo/$arch/$pkgver
              '';
            in
            assert !(disabled.config.environment.etc ? "pacman.d/mirrorlist");
            assert !(disabled.config.environment.etc ? "pacman.d/cachyos-mirrorlist");
            assert !(disabled.config.environment.etc ? "pacman.d/hooks/90-paccache.hook");
            assert etc."pacman.d/mirrorlist".text == expectedMirrorlist;
            assert etc."pacman.d/cachyos-mirrorlist".text == expectedCachyos;
            assert etc."pacman.d/mirrorlist".replaceExisting == true;
            assert etc."pacman.d/cachyos-mirrorlist".replaceExisting == true;
            assert lib.hasInfix "Exec = /usr/bin/paccache -rk0" etc."pacman.d/hooks/90-paccache.hook".text;
            assert etc."pacman.d/hooks/90-paccache.hook".replaceExisting == true;
            assert enabled.config.systemd.maskedUnits == [ "cachyos-rate-mirrors.timer" ];
            assert !(noDrop.config.environment.etc ? "pacman.d/hooks/90-paccache.hook");
            # Minimal schema (no systemd.maskedUnits, no assertions): disabled and
            # enabled-with-nothing-masked both evaluate; nothing is masked.
            assert !(disabledMinimal.config ? systemd);
            assert !(noDrop.config ? systemd);
            assert !(defaultMinimalEval.config.environment.etc ? "pacman.d/mirrorlist");
            # maskTimers on a schema without systemd.maskedUnits fails loudly:
            # reading environment.etc at all throws, not only a synthetic entry.
            assert
              !(builtins.tryEval (evalWith stub {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "http://arch.cache.example.test";
                  maskTimers = [ "cachyos-rate-mirrors.timer" ];
                };
              }).config.environment.etc).success;
            # proxyUrl = "" is rejected when enabled even with no mirrorlists
            # (its default), where the only entry is the local-cache hook.
            assert
              !(builtins.tryEval (evalWith stub {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "";
                };
              }).config.environment.etc).success;
            assert
              !(assertsOn {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "";
                };
              }).success;
            # ... and with proxyUrl unset (its str option has no default, so the
            # caller must still supply something valid when enabled).
            assert
              (assertsOn {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "http://arch.cache.example.test";
                };
              }).success;
            # A disabled module masks nothing, even with maskTimers set.
            assert (evalMod {
              nixcache.pacmanCache = {
                enable = false;
                maskTimers = [ "cachyos-rate-mirrors.timer" ];
              };
            }).config.systemd.maskedUnits == [ ];
            # proxyUrl = "" is rejected when enabled, with or without `assertions`:
            # the assertion fails, and reading any mirrorlist throws.
            assert !(assertsOn {
              nixcache.pacmanCache = {
                enable = true;
                proxyUrl = "";
              };
            }).success;
            assert
              !(builtins.tryEval (evalWith stub {
                nixcache.pacmanCache = {
                  enable = true;
                  proxyUrl = "";
                  mirrorlists = {
                    mirrorlist = {
                      proxyTail = "/$repo/os/$arch";
                      fallbackUrl = "https://geo.mirror.example.test/$repo/os/$arch";
                    };
                  };
                };
              }).config.environment.etc."pacman.d/mirrorlist".text).success;
            # maskTimers without systemd.maskedUnits fails in a schema with
            # `assertions` too, not only on the minimal one.
            assert !(assertsOnWith evalAssertOnly {
              nixcache.pacmanCache = {
                enable = true;
                proxyUrl = "http://arch.cache.example.test";
                maskTimers = [ "cachyos-rate-mirrors.timer" ];
              };
            }).success;
            assert (assertsOn {
              nixcache.pacmanCache = {
                enable = true;
                proxyUrl = "http://arch.cache.example.test";
              };
            }).success;
            assert !(defaultEval.config.environment.etc ? "nix/nix.custom.conf");
            assert !(defaultEval.config.environment.etc ? "pacman.d/mirrorlist");
            assert !(defaultEval.config.environment.etc ? "kache/config.toml");
            pkgs.runCommand "pacman-cache-eval" { } ''
              cp ${pkgs.writeText "mirrorlist" etc."pacman.d/mirrorlist".text} mirrorlist
              cp ${pkgs.writeText "cachyos-mirrorlist" etc."pacman.d/cachyos-mirrorlist".text} cachyos-mirrorlist
              cp ${pkgs.writeText "90-paccache.hook" etc."pacman.d/hooks/90-paccache.hook".text} 90-paccache.hook
              grep -Fq 'Server = http://arch.cache.example.test/$repo/os/$arch' mirrorlist
              grep -Fq 'Exec = /usr/bin/paccache -rk0' 90-paccache.hook
              [ "$(grep -n 'arch.cache.example.test' mirrorlist | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'geo.mirror.example.test' mirrorlist | head -n 1 | cut -d: -f1)" ]
              touch $out
            '';
          # Offline check of lib.mkCacheFront (full and minimal variants, text assertions, and nginx -t).
          cache-front-eval =
            let
              devHot = {
                backend = "dev-proxy";
                hot = {
                  a = true;
                  b = true;
                  srv = false;
                };
              };
              cat = {
                domain = "cache.example.test";
                nodes = {
                  a = "192.0.2.1";
                  b = "192.0.2.2";
                };
                channel = {
                  kind = "nix";
                  path = "/deploy/stable.json";
                  prefix = "/deploy/";
                };
                delivery = {
                  front = "edge.rollout.example.test";
                  canonical = "rollout.example.test";
                };
                kinds = {
                  nix = {
                    backend = "celler";
                    followRedirect = true;
                    writePaths = [ "/_api/" ];
                    hot = {
                      a = true;
                      b = false;
                      srv = false;
                    };
                  };
                  sccache = {
                    backend = "sccache";
                    methods = [
                      "GET"
                      "HEAD"
                      "PUT"
                      "POST"
                      "DELETE"
                    ];
                    maxBody = "512m";
                    hot = {
                      a = false;
                      b = false;
                      srv = false;
                    };
                  };
                  oci = {
                    backend = "zot";
                    methods = [
                      "GET"
                      "HEAD"
                      "PUT"
                      "POST"
                      "PATCH"
                      "DELETE"
                    ];
                    maxBody = "0";
                    unbuffered = true;
                    hot = {
                      a = false;
                      b = false;
                      srv = false;
                    };
                  };
                  crates = devHot;
                  rust = devHot;
                  npm = devHot;
                  pypi = devHot;
                  go = devHot;
                  typst = devHot;
                  jsr = devHot;
                  gh = devHot;
                  crs = devHot // {
                    cacheTtl = "365d";
                  };
                  tor = {
                    backend = "dev-proxy";
                    hot = {
                      a = false;
                      b = false;
                      srv = false;
                    };
                  };
                };
              };
              catMinimal = cat // {
                kinds = cat.kinds // {
                  nix = cat.kinds.nix // {
                    followRedirect = false;
                  };
                };
              };
              rust = {
                manifest = "channel-rust-stable.toml";
                pinFiles = [
                  "channel-rust-stable.toml"
                  "channel-rust-stable.toml.sha256"
                ];
                nightlyManifest = "channel-rust-nightly.toml";
                nightlyPinFile = "nightly-pin";
                srvPinDir = "/var/lib/rust-pin/current";
                frontPinDir = channelDir: "${channelDir}/pin";
                srvNightlyPinDir = "/var/lib/rust-pin/nightly/current";
                frontNightlyPinDir = channelDir: "${channelDir}/pin/nightly";
              };
              sysCa = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
              cf = self.lib.mkCacheFront {
                lib = nixpkgs.lib;
                inherit cat rust sysCa;
                followGateway = "s3-gw.internal.example.test:5443";
              };
              cfMin = self.lib.mkCacheFront {
                lib = nixpkgs.lib;
                cat = catMinimal;
                rust = null;
                followGateway = null;
                inherit sysCa;
              };
              cfBadFollow = self.lib.mkCacheFront {
                lib = nixpkgs.lib;
                inherit cat sysCa;
                rust = null;
                followGateway = null;
              };
              T = "@T@";
              tls = {
                cert = "${T}/c.crt";
                key = "${T}/c.key";
              };
              be = nixpkgs.lib.genAttrs (nixpkgs.lib.attrNames cf.devKinds) (_: "192.0.2.20:5443") // {
                nix = "192.0.2.21:5443";
                sccache = "192.0.2.22:5443";
                oci = {
                  addr = "127.0.0.1:5000";
                  name = "oci.internal.example.test";
                };
              };
              confs = {
                backend = cf.backend (
                  {
                    tree = "${T}/tree";
                    cacheDir = "${T}/idx";
                    resolver = "192.0.2.53";
                    pid = "${T}/b.pid";
                    metricsLog = "127.0.0.1:5531";
                  }
                  // tls
                );
                front-a = cf.front (
                  {
                    role = "a";
                    backends = be;
                    listen = [ "8444" ];
                    cacheDir = "${T}/hot";
                    resolver = "192.0.2.53";
                    caBundle = "${T}/c.crt";
                    pid = "${T}/fa.pid";
                    metricsLog = "127.0.0.1:5531";
                  }
                  // tls
                );
                front-b = cf.front (
                  {
                    role = "b";
                    backends = be;
                    listen = [ "8444" ];
                    cacheDir = "${T}/hot";
                    resolver = "192.0.2.53";
                    caBundle = "${T}/c.crt";
                    pid = "${T}/fb.pid";
                  }
                  // tls
                );
                srv = cf.srv (
                  {
                    tree = "${T}/tree";
                    cacheDir = "${T}/idx";
                    listen = [ "8443" ];
                    resolver = "192.0.2.53";
                    pid = "${T}/s.pid";
                    local = {
                      nix = "http://127.0.0.1:8080";
                    };
                  }
                  // tls
                );
                srv-fleet = cf.srv (
                  {
                    tree = "${T}/tree";
                    cacheDir = "${T}/idx";
                    listen = [ "8443" ];
                    fleetListen = [ "192.0.2.10:8443" ];
                    resolver = "192.0.2.53";
                    pid = "${T}/sf.pid";
                    local = {
                      nix = "http://127.0.0.1:8080";
                    };
                  }
                  // tls
                );
                min-backend = cfMin.backend (
                  {
                    tree = "${T}/tree";
                    cacheDir = "${T}/idx";
                    resolver = "192.0.2.53";
                    pid = "${T}/mb.pid";
                  }
                  // tls
                );
                min-front-a = cfMin.front (
                  {
                    role = "a";
                    backends = be;
                    listen = [ "8444" ];
                    cacheDir = "${T}/hot";
                    resolver = "192.0.2.53";
                    caBundle = "${T}/c.crt";
                    pid = "${T}/mfa.pid";
                  }
                  // tls
                );
                min-srv-fleet = cfMin.srv (
                  {
                    tree = "${T}/tree";
                    cacheDir = "${T}/idx";
                    listen = [ "8443" ];
                    fleetListen = [ "192.0.2.10:8443" ];
                    resolver = "192.0.2.53";
                    pid = "${T}/msf.pid";
                  }
                  // tls
                );
              };
              exporter = cf.exporterConfig { listen = "127.0.0.1:9113"; };
            in
            assert cf.domain == "cache.example.test";
            assert cf.host "crates" == "crates.cache.example.test";
            assert cf.followGateway == "s3-gw.internal.example.test:5443";
            assert cfMin.followGateway == null;
            assert cfMin.followUpstream == "";
            assert
              !(builtins.tryEval (
                cfBadFollow.front {
                  role = "a";
                  backends = { };
                  resolver = "192.0.2.53";
                }
              )).success;
            assert nixpkgs.lib.hasInfix "server_name crates.cache.example.test;" confs.front-a;
            assert nixpkgs.lib.hasInfix "server_name edge.rollout.example.test;" confs.front-a;
            assert nixpkgs.lib.hasInfix "upstream follow_gw" confs.front-a;
            assert nixpkgs.lib.hasInfix "server s3-gw.internal.example.test:5443 resolve;" confs.front-a;
            assert nixpkgs.lib.hasInfix "alias /channel/pin/channel-rust-stable.toml;" confs.front-a;
            assert nixpkgs.lib.hasInfix "location @direct_crates" confs.front-a;
            assert nixpkgs.lib.hasInfix "location @direct_crates" confs.front-b;
            assert nixpkgs.lib.hasInfix "location @follow_nix" confs.front-a;
            assert nixpkgs.lib.hasInfix "listen 192.0.2.10:8443 ssl;" confs.srv-fleet;
            assert !(nixpkgs.lib.hasInfix "listen 192.0.2.10:8443 ssl;" confs.srv);
            assert !(nixpkgs.lib.hasInfix "upstream follow_gw" confs.min-front-a);
            assert !(nixpkgs.lib.hasInfix "channel-rust-stable.toml" confs.min-front-a);
            assert !(nixpkgs.lib.hasInfix "listen 192.0.2.10:8443 ssl;" confs.min-srv-fleet);
            assert nixpkgs.lib.hasInfix ''namespace "cachefront"'' exporter;
            pkgs.runCommand "cache-front-eval"
              {
                nativeBuildInputs = with pkgs; [
                  nginx
                  openssl
                  python3
                ];
              }
              ''
                set -euo pipefail
                T=$PWD/t
                mkdir -p "$T/idx" "$T/hot" ${
                  nixpkgs.lib.concatMapStringsSep " " (k: ''"$T/tree/${k}"'') (nixpkgs.lib.attrNames cf.devKinds)
                }
                openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
                  -keyout "$T/c.key" -out "$T/c.crt" -subj "/CN=*.cache.example.test" 2>/dev/null

                ${nixpkgs.lib.concatStringsSep "\n" (
                  nixpkgs.lib.mapAttrsToList (n: c: ''
                    cp ${pkgs.writeText "${n}.conf" c} "$T/${n}.conf"
                    chmod u+w "$T/${n}.conf"
                    sed -i "s|@T@|$T|g" "$T/${n}.conf"
                    nginx -t -c "$T/${n}.conf" -e stderr -p "$T"
                  '') confs
                )}

                cp ${pkgs.writeText "exporter.hcl" exporter} "$T/exporter.hcl"
                python3 - "$T/exporter.hcl" <<'EOF'
                import sys
                text = open(sys.argv[1]).read()
                depth = 0
                for ch in text:
                    if ch == "{":
                        depth += 1
                    elif ch == "}":
                        depth -= 1
                        assert depth >= 0, "unbalanced closing brace in exporter.hcl"
                assert depth == 0, f"unclosed braces in exporter.hcl: {depth}"
                assert 'namespace "cachefront"' in text
                assert 'address = "127.0.0.1"' in text
                assert "port = 9113" in text
                EOF
                touch $out
              '';
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") (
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
            # Offline evaluation check of nixosModules.celler (disabled and enabled with GC and bootstrap).
            celler-module-eval =
              let
                mkCellerEval =
                  extra:
                  nixpkgs.lib.nixosSystem {
                    inherit (pkgs.stdenv.hostPlatform) system;
                    modules = [
                      self.nixosModules.celler
                      {
                        boot.loader.grub.enable = false;
                        fileSystems."/" = {
                          device = "none";
                          fsType = "tmpfs";
                        };
                        system.stateVersion = "26.05";
                      }
                      extra
                    ];
                  };
                disabled = mkCellerEval { };
                enabled = mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    sqliteWal = true;
                    requiresMountsFor = [ "/var/lib/celler" ];
                    settings = {
                      listen = "[::]:8080";
                      api-endpoint = "http://127.0.0.1:8080/";
                      database = {
                        type = "sqlite";
                        url = "sqlite:///var/lib/celler/db/server.db?mode=rwc";
                      };
                      storage = {
                        type = "local";
                        path = "/var/lib/celler/storage";
                      };
                      jwt = {
                        rs256-public-key-file = "/etc/celler/jwt-public.pem";
                      };
                      compression = {
                        type = "zstd";
                        level = 3;
                      };
                    };
                    gc.enable = true;
                    bootstrap = {
                      enable = true;
                      cachesFile = pkgs.writeText "caches.json" "[]";
                      instance = "example";
                      adminTokenFile = "/run/secrets/celler-admin";
                    };
                  };
                };
                fleet = mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    sqliteWal = true;
                    requiresMountsFor = [ "/var/lib/celler" ];
                    settings = {
                      listen = "[::]:8080";
                      api-endpoint = "http://127.0.0.1:8080/";
                      database = {
                        type = "sqlite";
                        url = "sqlite:///var/lib/celler/db/server.db?mode=rwc";
                      };
                      storage = {
                        type = "local";
                        path = "/var/lib/celler/storage";
                      };
                      jwt = {
                        rs256-public-key-file = "/etc/celler/jwt-public.pem";
                      };
                      compression = {
                        type = "zstd";
                        level = 3;
                      };
                    };
                    gc.enable = true;
                    bootstrap = {
                      enable = true;
                      cachesFile = pkgs.writeText "caches.json" "[]";
                      instance = "example";
                      adminTokenFile = "/run/secrets/celler-admin";
                    };
                    fleetsync = {
                      enable = true;
                      origin = "/fixture/origin";
                      pins = "/fixture/pins";
                      spool = "/fixture/spool";
                      runDir = "/fixture/run";
                      serverName = "fixture";
                      mirrorBaseUrl = "https://mirror.example.test";
                      mirrorHosts = [ "fixture-host" ];
                      pushTokenEnc = pkgs.writeText "push.enc" "x";
                      adminTokenEnc = pkgs.writeText "admin.enc" "x";
                      ageKeyFile = "/fixture/age.key";
                    };
                  };
                };
                esvc = enabled.config.systemd.services;
                etim = enabled.config.systemd.timers;
                fsvc = fleet.config.systemd.services;
                fpath = fleet.config.systemd.paths;
                ftim = fleet.config.systemd.timers;
                cellerCfgFile = enabled.config.nixcache.celler.configFile;
                gcExec = esvc.celler-gc.serviceConfig.ExecStart;
                cellerExec = esvc.celler.serviceConfig.ExecStart;
                cellerExecPre = nixpkgs.lib.concatStringsSep "\n" esvc.celler.serviceConfig.ExecStartPre;
                bootstrapExec = esvc.celler-bootstrap.serviceConfig.ExecStart;
                unsealExec = fsvc.celler-sync-unseal.serviceConfig.ExecStart;
                unsealEnv = fsvc.celler-sync-unseal.serviceConfig.Environment;
                syncUntilExec = fsvc.celler-fleet-sync.serviceConfig.ExecStart;
                mirrorExec = fsvc.celler-fleet-mirror.serviceConfig.ExecStart;
              in
              assert !(disabled.config.systemd.services ? celler);
              assert !(disabled.config.systemd.services ? celler-gc);
              assert !(disabled.config.systemd.services ? celler-bootstrap);
              assert !(disabled.config.environment.etc ? "celler/server.toml");
              assert builtins.all (a: a.assertion) enabled.config.assertions;
              # bootstrap.enable passes its assertions with all three options,
              # and fails when each of cachesFile/adminTokenFile/instance is
              # missing on its own.
              assert
                builtins.all (a: a.assertion) (mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    bootstrap = {
                      enable = true;
                      cachesFile = pkgs.writeText "caches.json" "[]";
                      instance = "example";
                      adminTokenFile = "/run/secrets/celler-admin";
                    };
                  };
                }).config.assertions;
              assert
                nixpkgs.lib.any (a: !a.assertion) (mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    bootstrap = {
                      enable = true;
                      instance = "example";
                      adminTokenFile = "/run/secrets/celler-admin";
                    };
                  };
                }).config.assertions;
              assert
                nixpkgs.lib.any (a: !a.assertion) (mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    bootstrap = {
                      enable = true;
                      cachesFile = pkgs.writeText "caches.json" "[]";
                      adminTokenFile = "/run/secrets/celler-admin";
                    };
                  };
                }).config.assertions;
              assert
                nixpkgs.lib.any (a: !a.assertion) (mkCellerEval {
                  nixcache.celler = {
                    enable = true;
                    bootstrap = {
                      enable = true;
                      cachesFile = pkgs.writeText "caches.json" "[]";
                      instance = "example";
                    };
                  };
                }).config.assertions;
              assert esvc ? celler;
              assert esvc ? celler-gc;
              assert esvc ? celler-bootstrap;
              assert etim ? celler-gc;
              assert etim ? celler-bootstrap;
              assert enabled.config.environment.etc ? "celler/server.toml";
              assert esvc.celler-bootstrap.wantedBy == [ "celler.service" ];
              assert builtins.elem "admin-token:/run/secrets/celler-admin"
                esvc.celler-bootstrap.serviceConfig.LoadCredential;
              assert esvc.celler.unitConfig.RequiresMountsFor == [ "/var/lib/celler" ];
              # fleetsync disabled by default: none of the six units exist.
              assert !(disabled.config.systemd.services ? celler-sync-unseal);
              assert !(disabled.config.systemd.services ? celler-fleet-sync);
              assert !(disabled.config.systemd.services ? celler-fleet-mirror);
              assert !(disabled.config.systemd.paths ? celler-fleet-mirror-request);
              assert !(disabled.config.systemd.paths ? celler-fleet-sync);
              assert !(disabled.config.systemd.timers ? celler-fleet-sync);
              assert !(esvc ? celler-sync-unseal);
              assert !(esvc ? celler-fleet-sync);
              assert !(esvc ? celler-fleet-mirror);
              assert !(enabled.config.systemd.paths ? celler-fleet-mirror-request);
              assert !(enabled.config.systemd.paths ? celler-fleet-sync);
              assert !(etim ? celler-fleet-sync);
              # fleetsync enabled: all six units exist with the exact wiring.
              assert builtins.all (a: a.assertion) fleet.config.assertions;
              assert fsvc ? celler-sync-unseal;
              assert fsvc ? celler-fleet-sync;
              assert fsvc ? celler-fleet-mirror;
              assert fpath ? celler-fleet-mirror-request;
              assert fpath ? celler-fleet-sync;
              assert ftim ? celler-fleet-sync;
              assert fsvc.celler-sync-unseal.wantedBy == [ "multi-user.target" ];
              assert fsvc.celler-sync-unseal.before == [
                "celler-fleet-sync.service"
                "celler-bootstrap.service"
              ];
              assert fsvc.celler-sync-unseal.serviceConfig.Type == "oneshot";
              assert fsvc.celler-sync-unseal.serviceConfig.RemainAfterExit == true;
              assert fsvc.celler-sync-unseal.serviceConfig.Environment == "SOPS_AGE_KEY_FILE=/fixture/age.key";
              assert fsvc.celler-fleet-sync.after == [
                "celler.service"
                "celler-sync-unseal.service"
                "network-online.target"
              ];
              assert fsvc.celler-fleet-sync.onSuccess == [ "celler-fleet-mirror.service" ];
              assert fsvc.celler-fleet-sync.wants == [
                "celler.service"
                "network-online.target"
              ];
              assert fsvc.celler-fleet-sync.requires == [ "celler-sync-unseal.service" ];
              assert fsvc.celler-fleet-sync.unitConfig.RequiresMountsFor == [
                "/fixture/origin"
                "/fixture/pins"
              ];
              assert fsvc.celler-fleet-sync.serviceConfig.Type == "oneshot";
              assert fsvc.celler-fleet-sync.serviceConfig.LoadCredential == [ "push-token:/fixture/run/push-token" ];
              assert fsvc.celler-fleet-sync.serviceConfig.StateDirectory == "celler-sync";
              assert fsvc.celler-fleet-sync.serviceConfig.TimeoutStartSec == "3h";
              assert fsvc.celler-fleet-sync.serviceConfig.Nice == 15;
              assert fsvc.celler-fleet-sync.serviceConfig.IOSchedulingClass == "idle";
              assert fsvc.celler-fleet-mirror.after == [
                "celler-fleet-sync.service"
                "celler-sync-unseal.service"
                "network-online.target"
              ];
              assert fsvc.celler-fleet-mirror.wants == [ "network-online.target" ];
              assert fsvc.celler-fleet-mirror.requires == [ "celler-sync-unseal.service" ];
              assert fsvc.celler-fleet-mirror.unitConfig.RequiresMountsFor == [ "/fixture/origin" ];
              assert fsvc.celler-fleet-mirror.restartIfChanged == false;
              assert fsvc.celler-fleet-mirror.stopIfChanged == false;
              assert fsvc.celler-fleet-mirror.serviceConfig.Type == "oneshot";
              assert fsvc.celler-fleet-mirror.serviceConfig.LoadCredential == [ "push-token:/fixture/run/push-token" ];
              assert fsvc.celler-fleet-mirror.serviceConfig.StateDirectory == "celler-sync";
              assert fsvc.celler-fleet-mirror.serviceConfig.TimeoutStartSec == "6h";
              assert fsvc.celler-fleet-mirror.serviceConfig.Nice == 19;
              assert fsvc.celler-fleet-mirror.serviceConfig.IOSchedulingClass == "idle";
              assert fpath.celler-fleet-mirror-request.wantedBy == [ "multi-user.target" ];
              assert fpath.celler-fleet-mirror-request.unitConfig.RequiresMountsFor == [ "/fixture/pins" ];
              assert fpath.celler-fleet-mirror-request.pathConfig.PathChanged == "/fixture/spool/request";
              assert fpath.celler-fleet-mirror-request.pathConfig.Unit == "celler-fleet-mirror.service";
              assert fpath.celler-fleet-sync.wantedBy == [ "multi-user.target" ];
              assert fpath.celler-fleet-sync.unitConfig.RequiresMountsFor == [
                "/fixture/origin"
                "/fixture/pins"
              ];
              assert fpath.celler-fleet-sync.pathConfig.PathChanged == [
                "/fixture/origin/channels/stable.json"
                "/fixture/pins"
              ];
              assert fpath.celler-fleet-sync.pathConfig.Unit == "celler-fleet-sync.service";
              assert ftim.celler-fleet-sync.wantedBy == [ "timers.target" ];
              assert ftim.celler-fleet-sync.timerConfig.OnActiveSec == "10min";
              assert ftim.celler-fleet-sync.timerConfig.OnUnitInactiveSec == "1d";
              assert ftim.celler-fleet-sync.timerConfig.RandomizedDelaySec == "2min";
              # fleetsync must not alter the pre-existing units.
              assert fsvc.celler.serviceConfig == esvc.celler.serviceConfig;
              assert fsvc.celler.unitConfig == esvc.celler.unitConfig;
              assert fsvc.celler-gc.serviceConfig == esvc.celler-gc.serviceConfig;
              assert fsvc.celler-bootstrap.serviceConfig == esvc.celler-bootstrap.serviceConfig;
              assert ftim.celler-gc.timerConfig == etim.celler-gc.timerConfig;
              assert ftim.celler-bootstrap.timerConfig == etim.celler-bootstrap.timerConfig;
              assert fleet.config.environment.etc."celler/server.toml".source == enabled.config.environment.etc."celler/server.toml".source;
              pkgs.runCommand "nixcache-celler-module-eval"
                {
                  nativeBuildInputs = with pkgs; [
                    bash
                    gnugrep
                    python3
                  ];
                }
                ''
                  set -euo pipefail
                  python3 - ${cellerCfgFile} <<'EOF'
                  import sys, tomllib

                  with open(sys.argv[1], "rb") as f:
                      cfg = tomllib.load(f)
                  assert cfg["listen"] == "[::]:8080", cfg
                  assert cfg["api-endpoint"] == "http://127.0.0.1:8080/", cfg
                  assert cfg["database"]["type"] == "sqlite", cfg
                  assert cfg["database"]["url"] == "sqlite:///var/lib/celler/db/server.db?mode=rwc", cfg
                  assert cfg["storage"]["type"] == "local", cfg
                  assert cfg["storage"]["path"] == "/var/lib/celler/storage", cfg
                  assert cfg["jwt"]["rs256-public-key-file"] == "/etc/celler/jwt-public.pem", cfg
                  assert cfg["compression"]["type"] == "zstd", cfg
                  assert cfg["compression"]["level"] == 3, cfg
                  EOF

                  printf '%s\n' ${nixpkgs.lib.escapeShellArg cellerExec} | grep -Fq '/bin/cellerd -f '
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg cellerExecPre} | grep -Fq 'PRAGMA journal_mode=WAL;'
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg bootstrapExec} | grep -Fq ' bootstrap '
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg bootstrapExec} | grep -Fq -- '--token-file %d/admin-token'
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg bootstrapExec} | grep -Fq -- '--instance'
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg bootstrapExec} | grep -Fq -- '--wait 90'
                  bash -n ${gcExec}
                  bash -n ${unsealExec}
                  bash -n ${syncUntilExec}
                  bash -n ${mirrorExec}
                  printf '%s\n' ${nixpkgs.lib.escapeShellArg unsealEnv} | grep -Fq 'SOPS_AGE_KEY_FILE=/fixture/age.key'
                  syncWorkerPath=$(grep -Eo '/nix/store/[a-z0-9]+-celler-fleet-sync/bin/celler-fleet-sync' ${syncUntilExec} | head -n 1)
                  test -n "$syncWorkerPath"
                  grep -Fq 'cellertools fleetsync' "$syncWorkerPath"
                  grep -Fq 'CELLER_URL=http://127.0.0.1:8080' "$syncWorkerPath"
                  grep -Fq 'CELLER_NAME=fixture' "$syncWorkerPath"
                  grep -Fq 'ORIGIN=/fixture/origin' "$syncWorkerPath"
                  grep -Fq 'PINS=/fixture/pins' "$syncWorkerPath"
                  grep -Fq 'RETAIN_SETS=3' "$syncWorkerPath"
                  grep -Fq '/bin/celler' "$syncWorkerPath"
                  grep -Fq 'cellertools fleetmirror' ${mirrorExec}
                  grep -Fq 'MIRROR_URL=https://mirror.example.test' ${mirrorExec}
                  grep -Fq 'ORIGIN=/fixture/origin' ${mirrorExec}
                  grep -Fq 'SPOOL=/fixture/spool' ${mirrorExec}
                  grep -Fq 'MIRROR_HOSTS=' ${mirrorExec}
                  grep -Fq 'fixture-host' ${mirrorExec}
                  grep -Fq '/bin/celler' ${mirrorExec}
                  touch $out
                '';
            # Offline check of the ccch OCI image: default name/tag, `.override` support,
            # `ccch --version`, and built archive inspection. No network.
            ccch-image =
              let
                ccch = self.packages.x86_64-linux.ccch;
                default = self.packages.x86_64-linux.ccch-image;
                overridden = default.override {
                  name = "registry.example/ccch";
                  tag = "test";
                };
              in
              assert default.imageName == "ccch";
              assert default.imageTag == ccch.version;
              assert overridden.imageName == "registry.example/ccch";
              assert overridden.imageTag == "test";
              assert builtins.isString overridden.drvPath;
              pkgs.runCommand "ccch-image-test"
                {
                  nativeBuildInputs = with pkgs; [
                    python3
                  ];
                }
                ''
                  ver=$(${ccch}/bin/ccch --version)
                  [ "$ver" = "ccch ${ccch.version}" ]
                  test -s ${default}
                  python3 - ${default} ${ccch} ${pkgs.cacert} ${ccch.version} <<'EOF'
                  import json, sys, tarfile

                  tar_path, ccch_out, cacert_out, version = sys.argv[1:5]
                  with tarfile.open(tar_path, "r:*") as tf:
                      manifest = json.load(tf.extractfile("manifest.json"))
                      assert len(manifest) == 1, manifest
                      assert manifest[0]["RepoTags"] == [f"ccch:{version}"], manifest
                      cfg = json.load(tf.extractfile(manifest[0]["Config"]))
                      c = cfg["config"]
                      assert c["Entrypoint"] == [f"{ccch_out}/bin/ccch"], c
                      assert c["Cmd"] == ["serve", "--config", "/etc/ccch/edge.toml"], c
                      assert c["User"] == "65534:65534", c
                      assert f"SSL_CERT_FILE={cacert_out}/etc/ssl/certs/ca-bundle.crt" in c["Env"], c
                  EOF
                  touch $out
                '';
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
            # Offline check of the cellertools OCI image: default name/tag, `.override` support, and
            # built archive inspection. No network.
            cellertools-image =
              let
                default = self.packages.x86_64-linux.cellertools-image;
                overridden = default.override {
                  name = "registry.example/cellertools";
                  tag = "test";
                };
              in
              assert default.imageName == "cellertools";
              assert default.imageTag == self.packages.x86_64-linux.cellertools.version;
              assert overridden.imageName == "registry.example/cellertools";
              assert overridden.imageTag == "test";
              assert builtins.isString overridden.drvPath;
              pkgs.runCommand "cellertools-image-test"
                {
                  nativeBuildInputs = with pkgs; [
                    python3
                  ];
                }
                ''
                  test -s ${default}
                  python3 - ${default} ${self.packages.x86_64-linux.cellertools} ${pkgs.cacert} ${self.packages.x86_64-linux.cellertools.version} <<'EOF'
                  import json, sys, tarfile

                  tar_path, cellertools_out, cacert_out, version = sys.argv[1:5]
                  with tarfile.open(tar_path, "r:*") as tf:
                      manifest = json.load(tf.extractfile("manifest.json"))
                      assert len(manifest) == 1, manifest
                      assert manifest[0]["RepoTags"] == [f"cellertools:{version}"], manifest
                      cfg = json.load(tf.extractfile(manifest[0]["Config"]))
                      c = cfg["config"]
                      assert c["Entrypoint"] == [f"{cellertools_out}/bin/cellertools"], c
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
                  cp ${ccch-src}/ccch/contrib/wasm-pack-seed/wasm-pack-seed.test.sh work/wasm-pack-seed.test.sh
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
                  cp ${ccch-src}/ccch/contrib/kache/kache-wrappers.test.sh work/kache-wrappers.test.sh
                  chmod -R u+w work
                  sed -i "s|/usr/bin/env bash|${pkgs.bash}/bin/bash|g" work/kache-wrappers.test.sh
                  grep -Fq "${self.packages.x86_64-linux.kache}/bin/kache" work/kache-corbet
                  ! grep -q '^export PATH=' work/kache-corbet
                  bash work/kache-wrappers.test.sh
                  touch $out
                '';
          }
        )
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-rfc-style);
    };
}
