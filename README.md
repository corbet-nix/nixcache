# nixcache — deploy ccch, the cache edge

This repository packages and deploys [ccch](https://git.corbet.ch/corbet-forge/cido), a cache edge
that keeps hot objects on local disk in front of an S3 store. It fetches published static
`x86_64-linux` binary releases for `ccch`, `kache`, `celler`, and `cellertools` by version and
checksum (nothing is compiled in this repository), packages the uncompiled shell wrappers from
`ccch-src`, provides NixOS and system-manager modules, builds OCI images, and exposes
`overlays.default`.

```
             clients (S3)                                   clients (S3)
                  |                                              |
                  v                                              v
           [ edge: site A ]                               [ edge: site B ]
            hot copies, spool                              hot copies, spool
                  \                                              /
                   \_____________ one S3 bucket ________________/
                                  (the store)  <- sweeper (one)
```

## Outputs

| Output | What |
|---|---|
| `packages.x86_64-linux.ccch` | The released static `ccch` binary of [ccch](https://git.corbet.ch/corbet-forge/cido), fetched by version and checksum (nothing is compiled here). |
| `packages.x86_64-linux.ccch-image` | An OCI image of the edge (`x86_64-linux`): entrypoint `ccch`, command `serve --config /etc/ccch/edge.toml`, user `65534:65534`, tag `<version>`. `name` and `tag` can be overridden. |
| `packages.<system>.sccache-corbet` | Shell wrapper `sccache-corbet` packaged from `ccch-src` (`ccch/contrib/sccache/sccache-corbet`). |
| `packages.<system>.kache-toolchain-reset` | Shell wrapper `kache-toolchain-reset` packaged from `ccch-src` (`ccch/contrib/kache/kache-toolchain-reset`). |
| `packages.x86_64-linux.kache` | [kache](https://github.com/kunobi-ninja/kache), the third-party compiler cache, with our patches: the released static programs `kache` and `kache-engine` of [ccch](https://git.corbet.ch/corbet-forge/cido), fetched by version and checksum (nothing is compiled here). |
| `packages.x86_64-linux.kache-corbet` | Shell wrapper `kache-corbet` packaged from `ccch-src` (`ccch/contrib/kache/kache-corbet`), wired to `packages.x86_64-linux.kache`. |
| `packages.x86_64-linux.celler` | [celler](https://github.com/celler-cache/celler), the Nix binary cache server, unpatched: the released static programs `cellerd` and `celler` of [cido](https://git.corbet.ch/corbet-forge/cido), fetched by version and checksum (nothing is compiled here). |
| `packages.x86_64-linux.celler-image` | An OCI image of the Celler server: entrypoint `cellerd`, user `65534:65534`, tag `<version>`. `name`, `tag` and `extraContents` can be overridden. |
| `packages.x86_64-linux.cellertools` | `cellertools`, the tools that bootstrap, fill and mirror a Celler cache (`bootstrap`, `push`, `mirrorpush`, `fleetsync`, `fleetmirror`): the released static program of [cido](https://git.corbet.ch/corbet-forge/cido), fetched by version and checksum (nothing is compiled here). |
| `packages.x86_64-linux.wasm-pack-seed` | Shell wrapper `wasm-pack-seed` packaged from `ccch-src` (`ccch/contrib/wasm-pack-seed`). |
| `packages.x86_64-linux.default` | `ccch`. |
| `overlays.default` | Exposes `sccache-corbet` and `kache-toolchain-reset` on all supported systems, plus `ccch`, `kache`, `celler`, `cellertools`, `kache-corbet`, and `wasm-pack-seed` on `x86_64-linux`. |
| `nixosModules.edge` | `nixcache.edges.<name>`: one edge per attribute, as the systemd service `ccch-<name>`. |
| `nixosModules.sweep` | `nixcache.sweep`: the store sweeper, a oneshot service on a timer. |
| `nixosModules.celler` | `nixcache.celler`: Celler Nix binary cache server, optional SQLite WAL pragma, looping GC timer, `cellertools bootstrap` reconciler, and parameterized fleet replication (`nixcache.celler.fleetsync`: unseal, fleet-sync, fleet-mirror, path units, timer; all values are options). Opt-in (`enable = true`). |
| `nixosModules.default` | All three of the above (`celler` defaults to disabled). |
| `systemManagerModules.kacheHostPolicy` | `nixcache.kacheHostPolicy`: writes kache's host layer (`/etc/kache/config.toml`). Opt-in (`enable = true`). |
| `systemManagerModules.nixCache` | `nixcache.nixCache`: writes signed Nix binary-cache client configuration (`/etc/nix/nix.custom.conf`). Opt-in (`enable = true`). |
| `systemManagerModules.pacmanCache` | `nixcache.pacmanCache`: pacman caching-proxy mirrorlists with public fallback and a `paccache` cleanup hook. Opt-in (`enable = true`). |
| `systemManagerModules.default` | `kacheHostPolicy`, `nixCache`, and `pacmanCache` (all disabled by default). |
| `lib.mkDownloadProxy` | Builtins-only builder returning `env`, `toolEnv`, `fetchEnv`, `fetchEnvSh`, `cargoSource`, and `cargoHomeConfig`. |
| `lib.mkKachePolicy` | Shared kache policy table (`policy`), free-space floor rule (`recoveryFloor`), and host layer (`hostConfig`). |
| `lib.mkCacheProfile` | Builtins-only view over a compile-cache profile (`p`, `toolchain`, `classNames`, `envFor`, `endpointFor`). |
| `lib.mkKacheConfig` | Renders a class `kache-<class>.toml` file from a compile-cache profile, store volume size, and policy. |
| `lib.mkCacheFront` | Parameterized nginx / Angie cache-front (`backend`, `front`, `srv`) and `prometheus-nginxlog-exporter` HCL generator. |
| `checks.<system>.overlay-eval` | Offline evaluation check of `overlays.default`. |
| `checks.<system>.sccache-corbet` | Offline test of the packaged `sccache-corbet` wrapper. |
| `checks.x86_64-linux.ccch` | The `ccch` package. |
| `checks.x86_64-linux.ccch-image` | Offline check of `ccch-image` (default name/tag, `.override`, `ccch --version`, and OCI config). |
| `checks.x86_64-linux.kache` | The `kache` package. |
| `checks.x86_64-linux.celler` | The `celler` package. |
| `checks.x86_64-linux.celler-image` | Offline check of `celler-image` (default name/tag, `.override`, and OCI config). |
| `checks.x86_64-linux.cellertools` | The `cellertools` package. |
| `checks.x86_64-linux.wasm-pack-seed` | Offline test of the packaged `wasm-pack-seed` wrapper. |
| `checks.x86_64-linux.kache-wrappers` | Offline test of the packaged `kache-corbet` and `kache-toolchain-reset` wrappers. |
| `checks.x86_64-linux.module-eval` | Evaluation of the example configuration with the default module. |
| `checks.x86_64-linux.celler-module-eval` | Offline evaluation and checks of `nixosModules.celler` (disabled and enabled with GC and bootstrap, plus the `fleetsync` fleet-replication units). |
| `checks.<system>.download-proxy-eval` | Offline check of `lib.mkDownloadProxy` (`fetchEnvSh` under `bash -e`, `cargoSource`, `cargoHomeConfig`). |
| `checks.<system>.kache-lib-eval` | Offline check of `lib.{mkKachePolicy,mkCacheProfile,mkKacheConfig}` and (on `x86_64-linux`) `kache config list`. |
| `checks.<system>.kache-host-policy-eval` | Offline evaluation of `systemManagerModules.kacheHostPolicy`. |
| `checks.<system>.nix-cache-eval` | Offline evaluation of `systemManagerModules.nixCache` (disabled and enabled, deduplication, `connect-timeout`). |
| `checks.<system>.pacman-cache-eval` | Offline evaluation of `systemManagerModules.pacmanCache` (mirrorlists, cleanup hook, masked timers) and `systemManagerModules.default`. |
| `checks.<system>.cache-front-eval` | Offline evaluation and `nginx -t` validation of `lib.mkCacheFront` (full and minimal variants plus exporter HCL). |
| `formatter.<system>` | `nixfmt-rfc-style`. |

The old paths `services.ccch.edges` and `services.ccch.sweep` still work and warn (renamed to `nixcache.edges` and `nixcache.sweep`).

Systems are `x86_64-linux` and `aarch64-linux`; `ccch`, `kache`, `celler`, `cellertools`, and outputs depending on them are `x86_64-linux` only.

## Usage

The flake has no `homeManagerModules` output.

```nix
{
  inputs.nixcache.url = "git+https://git.corbet.ch/corbet-nix/nixcache.git";

  outputs = { self, nixpkgs, nixcache }: {
    nixosConfigurations.host-a = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        nixcache.nixosModules.default

        {
          nixcache.edges.site = {
            settings = {
              listen = [ "127.0.0.1:7090" ];
              store_dir = "/var/lib/ccch/store";
              spool_dir = "/var/lib/ccch/spool";
              backend = {
                endpoint = "https://s3.example.org";
                region = "eu-example-1";
                bucket = "cache";
                credentials_file = "/run/credentials/ccch-site.service/store";
              };
              barrier = {
                relative = 0.05;
                absolute_gib = 100;
              };
              bucket = [
                {
                  name = "kache-trusted";
                  prefix = "kache/trusted/";
                  class = "build-trusted";
                  anonymous_read = true;
                }
              ];
              credential = [
                {
                  file = "/run/credentials/ccch-site.service/writer";
                  write = [ "kache-trusted" ];
                }
              ];
            };
            credentials = {
              store = "/run/secrets/store.ini";
              writer = "/run/secrets/writer.ini";
            };
          };

          nixcache.sweep = {
            enable = true;
            credentials.store = "/run/secrets/store-delete.ini";
            settings = {
              store_dir = "/var/empty";
              spool_dir = "/var/empty";
              backend = {
                endpoint = "https://s3.example.org";
                region = "eu-example-1";
                bucket = "cache";
                credentials_file = "/run/credentials/ccch-sweep.service/store";
              };
              barrier = {
                relative = 0.05;
                absolute_gib = 100;
              };
              bucket = [];
              sweep = {
                allowance_tib = 3;
                cap_tib = 1.5;
                floor_tib = 1;
                barrier = {
                  relative = 0.05;
                  absolute_gib = 100;
                };
                edges = [ "site" ];
              };
            };
          };
        }
      ];
    };
  };
}
```

A complete edge and sweeper are in [examples/nixos.nix](examples/nixos.nix), which is also what the
`module-eval` check evaluates.

## Options: `nixcache.edges.<name>`

An edge runs as `ccch-<name>.service`. The unit runs
`ccch check-config --config <configFile>` as `ExecStartPre` and `ccch serve --config <configFile>`
as `ExecStart`, restarts always after 5 seconds, and runs as the configured user and group. For
every edge the module creates that user and group, creates `store_dir` and `spool_dir` through
tmpfiles (mode `0750`), and applies systemd hardening (`NoNewPrivileges`, `PrivateTmp`,
`ProtectHome`, `ProtectSystem = "strict"`). `ReadWritePaths` covers `store_dir`, `spool_dir` and
the directory of `metrics_file` when that setting is present, plus the `path` of every
`foreign_cache` entry in `settings`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.edges` | attribute set of submodules | `{ }` | Edges on this host, by name. |
| `nixcache.edges.<name>.package` | package | `nixcache.packages.${system}.ccch` | The ccch package the unit runs. |
| `nixcache.edges.<name>.settings` | TOML value (attribute set) | `{ }` | The ccch configuration as Nix values; `edge_id` is set to the attribute name. The ccch format requires `store_dir`, `spool_dir`, `backend`, `barrier`, `bucket` and `listen`. |
| `nixcache.edges.<name>.credentials` | attribute set of paths | `{ }` | Secret files handed to the unit with `LoadCredential`, as `id = host path`. |
| `nixcache.edges.<name>.credentialPath` | function from string to string | `id: "/run/credentials/ccch-${name}.service/${id}"` | Read-only. Builds the in-unit path of a credential. |
| `nixcache.edges.<name>.user` | string | `"ccch"` | User the unit runs as. |
| `nixcache.edges.<name>.group` | string | `"ccch"` | Group the unit runs as. |
| `nixcache.edges.<name>.serviceConfig` | attribute set | `{ }` | Extra systemd `[Service]` settings for this edge, merged over the module's own. |
| `nixcache.edges.<name>.configFile` | path | Generated TOML file `ccch-<name>.toml` | Read-only. The rendered configuration. |

Secrets do not enter the Nix store: list them in `credentials` and refer to them from `settings`
with `credentialPath "<id>"`.

## Options: `nixcache.sweep`

When enabled, the module defines `ccch-sweep.service` (oneshot, `DynamicUser`) running
`ccch sweep --config <configFile>`, and `ccch-sweep.timer` with `Persistent = true` and
`RandomizedDelaySec = 15m`. The same systemd hardening as the edge applies, and `ReadWritePaths`
covers the directory of `metrics_file` when that setting is present.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.sweep.enable` | boolean | `false` | Enable the store sweeper. |
| `nixcache.sweep.package` | package | `nixcache.packages.${system}.ccch` | The ccch package the unit runs. |
| `nixcache.sweep.settings` | TOML value (attribute set) | `{ }` | The ccch configuration, containing a `[sweep]` section. `store_dir` and `spool_dir` are required by the ccch format but unused by the sweeper. |
| `nixcache.sweep.credentials` | attribute set of paths | `{ }` | Secret files handed to the unit with `LoadCredential`, as `id = host path`; inside the unit at `/run/credentials/ccch-sweep.service/<id>`. |
| `nixcache.sweep.onCalendar` | string | `"daily"` | systemd `OnCalendar` expression for the timer. |
| `nixcache.sweep.dryRun` | boolean | `false` | Append `--dry-run` to the command. |

The value of `settings` is passed to ccch unchanged (with `edge_id = "sweep"`); the meaning of the
individual keys is defined by ccch's own configuration format.

## Options: `nixcache.celler`

Import `nixcache.nixosModules.celler` (or `nixcache.nixosModules.default`) and set
`nixcache.celler.enable = true;` to run `cellerd` as `celler.service` with configuration rendered
to `/etc/celler/server.toml`, a dedicated system user/group, tmpfiles-managed directories (mode
`0750`), and systemd hardening (`NoNewPrivileges`, `PrivateTmp`, `ProtectHome`,
`ProtectSystem = "strict"`).

### Server options (`nixcache.celler.*`)

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.celler.enable` | boolean | `false` | Enable the Celler Nix binary cache server. |
| `nixcache.celler.package` | package | `nixcache.packages.${system}.celler` | Package providing `cellerd`. |
| `nixcache.celler.user` | string | `"celler"` | System user for `celler.service` and `celler-gc.service`. |
| `nixcache.celler.group` | string | `"celler"` | System group for `celler.service` and `celler-gc.service`. |
| `nixcache.celler.dataDir` | string | `"/var/lib/celler"` | Base directory for storage and optional SQLite metadata. |
| `nixcache.celler.storageDir` | string | `"${dataDir}/storage"` | Directory for Celler chunk/object storage. |
| `nixcache.celler.dbDir` | string | `"${dataDir}/db"` | Directory for Celler SQLite database files. |
| `nixcache.celler.settings` | TOML value (attribute set) | `{ }` | Freeform `server.toml` settings (`listen`, `api-endpoint`, `database`, `storage`, `jwt`, `chunking`, `compression`, `garbage-collection`, etc.). |
| `nixcache.celler.configFile` | path | Generated `celler-server.toml` | Read-only. The rendered configuration file. |
| `nixcache.celler.sqliteWal` | boolean | `false` | Run `sqlite3 ${dbDir}/server.db 'PRAGMA journal_mode=WAL;'` in `ExecStartPre`. |
| `nixcache.celler.extraExecStartPre` | list of strings | `[ ]` | Extra `ExecStartPre` commands prepended before the SQLite WAL pragma. |
| `nixcache.celler.requiresMountsFor` | list of strings | `[ ]` | `unitConfig.RequiresMountsFor` entries for `celler.service`. |
| `nixcache.celler.serviceConfig` | attribute set | `{ }` | Extra systemd `[Service]` settings merged over the module defaults. |

### Garbage collection options (`nixcache.celler.gc.*`)

When enabled, defines `celler-gc.service` (oneshot, looping `cellerd -f /etc/celler/server.toml --mode garbage-collector-once` until fewer than `chunkBatchLimit` orphan chunks are freed or `maxPasses` is reached) and `celler-gc.timer`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.celler.gc.enable` | boolean | `false` | Enable periodic looping Celler garbage collection. |
| `nixcache.celler.gc.onCalendar` | string | `"daily"` | systemd `OnCalendar` schedule for `celler-gc.timer`. |
| `nixcache.celler.gc.randomizedDelaySec` | string | `"1m"` | `RandomizedDelaySec` for `celler-gc.timer`. |
| `nixcache.celler.gc.maxPasses` | positive integer | `20` | Maximum GC passes per run. |
| `nixcache.celler.gc.chunkBatchLimit` | positive integer | `65535` | Orphan chunk batch limit per pass. |
| `nixcache.celler.gc.readWritePaths` | list of strings | `[ dataDir ]` | `ReadWritePaths` granted to `celler-gc.service`. |

### Bootstrap reconciler options (`nixcache.celler.bootstrap.*`)

When enabled, defines `celler-bootstrap.service` (oneshot, `DynamicUser`, `wantedBy = [ "celler.service" ]`, loading `adminTokenFile` via `LoadCredential` as `admin-token`) and `celler-bootstrap.timer`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.celler.bootstrap.enable` | boolean | `false` | Enable periodic `cellertools bootstrap` cache declaration reconciliation. |
| `nixcache.celler.bootstrap.package` | package | `nixcache.packages.${system}.cellertools` | Package providing `cellertools`. |
| `nixcache.celler.bootstrap.url` | string | `"http://127.0.0.1:8080"` | Base URL of the Celler server API. |
| `nixcache.celler.bootstrap.cachesFile` | null or path | `null` | Path to cache declarations (`--caches`); required when enabled. |
| `nixcache.celler.bootstrap.instance` | string | `""` | Instance name (`--instance`); required non-empty when enabled. |
| `nixcache.celler.bootstrap.waitSeconds` | positive integer | `90` | Seconds to wait for the server (`--wait`). |
| `nixcache.celler.bootstrap.adminTokenFile` | null or path | `null` | Host path to the admin token loaded via `LoadCredential`; required when enabled. |
| `nixcache.celler.bootstrap.after` | list of strings | `[ ]` | Extra systemd `after` units for `celler-bootstrap.service`. |
| `nixcache.celler.bootstrap.requires` | list of strings | `[ ]` | Extra systemd `requires` units for `celler-bootstrap.service`. |
| `nixcache.celler.bootstrap.timer.onActiveSec` | string | `"5min"` | `OnActiveSec` for `celler-bootstrap.timer`. |
| `nixcache.celler.bootstrap.timer.onUnitInactiveSec` | string | `"1d"` | `OnUnitInactiveSec` for `celler-bootstrap.timer`. |

## Options: `nixcache.kacheHostPolicy` (system-manager)

Import `nixcache.systemManagerModules.kacheHostPolicy` (or `nixcache.systemManagerModules.default`) and set `nixcache.kacheHostPolicy.enable = true;` to write kache's host layer at `/etc/kache/config.toml`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.kacheHostPolicy.enable` | boolean | `false` | Write `/etc/kache/config.toml` with the kache host-layer policy. |
| `nixcache.kacheHostPolicy.explainMiss` | boolean | `false` | Emit `explain_miss = true` in `[cache]`. |
| `nixcache.kacheHostPolicy.extraPolicy` | attribute set of strings | `{ }` | Extra or overriding `[cache]` policy keys (TOML value strings). |
| `nixcache.kacheHostPolicy.text` | string | `mkKachePolicy` `hostConfig` | Rendered file text; override to supply pre-built policy text directly. |

## Options: `nixcache.nixCache` (system-manager)

Import `nixcache.systemManagerModules.nixCache` (or `nixcache.systemManagerModules.default`) and set `nixcache.nixCache.enable = true;` to write `/etc/nix/nix.custom.conf` with `extra-substituters`, `extra-trusted-public-keys`, and optional `connect-timeout` (for Determinate Nix hosts).

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.nixCache.enable` | boolean | `false` | Write `/etc/nix/nix.custom.conf`. |
| `nixcache.nixCache.substituters` | list of strings | `[ ]` | Ordered binary cache URLs (deduplicated). |
| `nixcache.nixCache.trustedPublicKeys` | list of strings | `[ ]` | Ordered public keys corresponding to `substituters` (deduplicated). |
| `nixcache.nixCache.extraExperimentalFeatures` | list of strings | `[ "nix-command" "flakes" ]` | Extra features via `extra-experimental-features =`, appended (never replacing platform defaults). |
| `nixcache.nixCache.connectTimeout` | null or positive integer | `null` | Optional `connect-timeout` in seconds. |
| `nixcache.nixCache.replaceExisting` | boolean | `true` | Passed to `environment.etc."nix/nix.custom.conf".replaceExisting`. |
| `nixcache.nixCache.headerComment` | string | `"# Managed by nixcache systemManagerModules.nixCache."` | Header line at the top of the file (empty for none). |

## Options: `nixcache.pacmanCache` (system-manager)

Import `nixcache.systemManagerModules.pacmanCache` (or `nixcache.systemManagerModules.default`) and set `nixcache.pacmanCache.enable = true;` to point pacman mirrorlists at a LAN caching proxy (such as `pacoloco`) with public fallback mirrors, and to drop the local package cache after each transaction. Callers declare `pacman-contrib` in their own package list.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixcache.pacmanCache.enable` | boolean | `false` | Write mirrorlists and the cleanup hook. |
| `nixcache.pacmanCache.proxyUrl` | string | — (required when enabled) | Caching-proxy base URL (must be non-empty when enabled). |
| `nixcache.pacmanCache.mirrorlists` | attribute set of submodules | `{ }` | Each `<name>` writes `/etc/pacman.d/<name>`: `proxyTail`, `fallbackUrl`, and optional `comment` (default `""`). |
| `nixcache.pacmanCache.dropLocalCache` | boolean | `true` | Write `pacman.d/hooks/90-paccache.hook` running `paccache -rk0`. |
| `nixcache.pacmanCache.maskTimers` | list of strings | `[ ]` | Units masked via `systemd.maskedUnits` (e.g. mirror-ranking timers). |

## Library helpers (`lib.*`)

- `lib.mkDownloadProxy { downloadProxy, ccidDevProfile ? null, sourceName ? "fleet-cache", headerComment ? ... }` — builtins-only builder returning `{ env, toolEnv, fetchEnv, fetchEnvSh, cargoSource, cargoHomeConfig }`.
- `lib.mkKachePolicy { lib, explainMiss ? false, extraPolicy ? { } }` — returns `{ policy, recoveryFloor, hostConfig }`. `recoveryFloor volumeBytes` returns `min (volumeBytes / 20) (100 GiB)`.
- `lib.mkCacheProfile { profile }` — builtins-only view returning `{ p, toolchain, classNames, envFor, endpointFor }`.
- `lib.mkKacheConfig { pkgs, profile, class, volumeBytes, policy ? null, runtimeDir ? null, fallback ? null }` — writes `kache-<class>.toml` for `KACHE_CONFIG`.
- `lib.mkCacheFront { lib, cat, rust ? null, followGateway ? null, sysCa ? "/etc/ssl/certs/ca-certificates.crt" }` — returns `{ cat, domain, host, devKinds, exporterConfig, followGateway, followUpstream, backend, front, srv }` for reverse-proxy cache tiers and `prometheus-nginxlog-exporter`.

## Kubernetes

`packages.x86_64-linux.ccch-image` holds no secret and runs as uid/gid `65534`. Mount the configuration
at `/etc/ccch/edge.toml`, mount key pairs as files referenced from it, and put `store_dir` and
`spool_dir` on the node's local disk (a hostPath or a local volume). The image entrypoint is `ccch`
and its default command is `serve --config /etc/ccch/edge.toml`; a container that needs another
subcommand overrides the command at run time, for example
`["sweep", "--config", "/etc/ccch/sweep.toml"]`.

## Flake inputs and related repositories

| Input | Source | Role |
|---|---|---|
| `nixpkgs` | `github:NixOS/nixpkgs/nixos-unstable` | Package set used for the build and the modules. |
| `ccch-src` | `git+https://git.corbet.ch/corbet-forge/cido.git`, `flake = false` | Supplies only the uncompiled `ccch/contrib/` wrapper scripts (`sccache-corbet`, `kache-corbet`, `kache-toolchain-reset`, `wasm-pack-seed`) and their test suites. `ccch` itself is fetched as a published binary release. |

The ccch source is the only non-nixpkgs input; no other `nix*` repository lists `nixcache` as a
flake input.

## Checks and tests

`nix flake check` evaluates the `checks` outputs for both systems:

- `checks.<system>.overlay-eval` evaluates `overlays.default` on each system.
- `checks.<system>.sccache-corbet` tests the packaged `sccache-corbet` wrapper offline.
- `checks.x86_64-linux.ccch` fetches the released `ccch` package.
- `checks.x86_64-linux.ccch-image` checks `ccch-image` (default name/tag, `.override`, `ccch --version`, and OCI config) offline.
- `checks.x86_64-linux.wasm-pack-seed` and `checks.x86_64-linux.kache-wrappers` test the remaining wrapper scripts offline.
- `checks.x86_64-linux.module-eval` evaluates a NixOS system made of `nixosModules.default`, the
  example configuration and a minimal tmpfs root, and writes the `ExecStart` of `ccch-site` and
  `ccch-sweep` plus the `ccch-sweep` timer's `OnCalendar` value to its output. It verifies that the
  example evaluates and that the units and timer render.
- `checks.x86_64-linux.celler-module-eval` evaluates `nixosModules.celler` both disabled and
  enabled (with SQLite WAL, GC, bootstrap), validates the generated TOML with `python3`
  `tomllib`, inspects `ExecStart`/`ExecStartPre`/`LoadCredential`/`wantedBy`, and checks the
  generated `celler-gc` script with `bash -n`.
- `checks.<system>.download-proxy-eval`, `checks.<system>.kache-lib-eval`,
  `checks.<system>.kache-host-policy-eval`, `checks.<system>.nix-cache-eval`,
  `checks.<system>.pacman-cache-eval`, and `checks.<system>.cache-front-eval` verify the
  `lib.*` helpers and the system-manager modules offline (including `kache config list`
  validation on `x86_64-linux` and `nginx -t` validation of generated cache-front configs).

Continuous integration selects checks in `.ci/ccid.toml` and runs them through `.ci/run-cached.sh`
with a cached result store:

- The `verify` job (`native`, `eval`, `list`) runs on push to `main`, on pull requests and on
  manual dispatch.
- The `heavy` job (`all-systems`, the multi-architecture evaluation) runs on manual dispatch only.

The Forgejo workflow files in `.forgejo/workflows/` are generated from that configuration.

## License

MIT OR Apache-2.0 (this repository). ccch itself is LGPL-3.0-only WITH LGPL-3.0-linking-exception.
