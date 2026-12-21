# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/pacman-cache.nix — system-manager module pointing pacman mirrorlists
# at a LAN caching proxy (such as pacoloco) with public fallback mirrors, and
# dropping the local package cache after each transaction. Callers declare
# `pacman-contrib` (for `paccache`) in their own package list.
{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixcache.pacmanCache;
  hasMaskedUnits = options ? systemd && options.systemd ? maskedUnits;
  # The proxyUrl check is an assertion where the schema has `assertions`,
  # and a failed evaluation where it has not.
  hasAssertions = options ? assertions;
in
{
  options.nixcache.pacmanCache = {
    enable = lib.mkEnableOption "pacman caching proxy mirrorlists and local-cache cleanup hook";
    proxyUrl = mkOption {
      type = types.str;
      description = "Base URL of the caching proxy prepended to each mirrorlist's `proxyTail` (must be non-empty when enabled).";
    };
    mirrorlists = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            proxyTail = mkOption {
              type = types.str;
              description = "Path appended to `proxyUrl` for this mirrorlist (for example `/$repo/os/$arch`).";
            };
            fallbackUrl = mkOption {
              type = types.str;
              description = "Public fallback mirror written after the proxy `Server =` line.";
            };
            comment = mkOption {
              type = types.str;
              default = "";
              description = "Optional comment line(s) written at the top of the mirrorlist.";
            };
          };
        }
      );
      default = { };
      description = "Mirrorlists to write under `/etc/pacman.d/<name>`, each with the caching proxy first and a public fallback second.";
    };
    dropLocalCache = mkOption {
      type = types.bool;
      default = true;
      description = "Write the `90-paccache.hook` post-transaction hook running `paccache -rk0`.";
    };
    maskTimers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Systemd units to mask via `systemd.maskedUnits` (for example mirror-ranking timers).";
    };
  };

  config = lib.mkMerge [
    # Assertions are only emitted into a schema that declares `assertions`
    # (system-manager does; minimal callers may not). A caller without them
    # still gets the checks below, which throw from the entries they read.
    (lib.optionalAttrs hasAssertions (lib.mkIf cfg.enable {
      assertions =
        [
          {
            assertion = cfg.proxyUrl != "";
            message = "nixcache.pacmanCache.proxyUrl must be non-empty when nixcache.pacmanCache is enabled.";
          }
        ]
        # Masking on a schema without systemd.maskedUnits would silently do
        # nothing, so it is an assertion when the schema has assertions (and a
        # throwing entry below when it has not).
        ++ lib.optional (!hasMaskedUnits) {
          assertion = cfg.maskTimers == [ ];
          message = "nixcache.pacmanCache.maskTimers is set but this system-manager schema has no systemd.maskedUnits option.";
        };
    }))

    (lib.mkIf cfg.enable {
      # Reading anything under environment.etc fails when the configuration is
      # unusable, whichever entries it happens to contain: an empty proxyUrl
      # would otherwise write a broken `Server =` line (or, with no
      # mirrorlists, silently emit only the local-cache hook), and masking
      # timers on a schema without systemd.maskedUnits would silently do
      # nothing.
      environment.etc = lib.throwIf (cfg.proxyUrl == "")
        "nixcache.pacmanCache.proxyUrl must be non-empty when nixcache.pacmanCache is enabled."
        (lib.throwIf (cfg.maskTimers != [ ] && !hasMaskedUnits)
          "nixcache.pacmanCache.maskTimers is set but this system-manager schema has no systemd.maskedUnits option."
          (lib.mkMerge [
            (lib.mapAttrs' (
              name: m:
              lib.nameValuePair "pacman.d/${name}" {
                replaceExisting = true;
                text =
                  lib.optionalString (m.comment != "") "${m.comment}\n"
                  + "Server = ${cfg.proxyUrl}${m.proxyTail}\n"
                  + "Server = ${m.fallbackUrl}\n";
              }
            ) cfg.mirrorlists)
            (lib.mkIf cfg.dropLocalCache {
              "pacman.d/hooks/90-paccache.hook" = {
                replaceExisting = true;
                text = ''
                  [Trigger]
                  Operation = Install
                  Operation = Upgrade
                  Type = Package
                  Target = *

                  [Action]
                  Description = Dropping downloaded packages kept by the pacman cache proxy
                  When = PostTransaction
                  Exec = /usr/bin/paccache -rk0
                '';
              };
            })
          ]));
    })

    # Only emit `systemd.maskedUnits` into a schema that declares it, and only
    # while the module is enabled (maskTimers on a disabled module does
    # nothing). A caller without the option is fine when nothing is masked;
    # masking timers there fails through environment.etc above.
    (lib.optionalAttrs hasMaskedUnits (
      lib.mkIf (cfg.enable && cfg.maskTimers != [ ]) { systemd.maskedUnits = cfg.maskTimers; }
    ))
  ];
}
