# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/pacman-cache.nix — system-manager module pointing pacman mirrorlists
# at a LAN caching proxy (such as pacoloco) with public fallback mirrors, and
# dropping the local package cache after each transaction. Callers declare
# `pacman-contrib` (for `paccache`) in their own package list.
{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixcache.pacmanCache;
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

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.proxyUrl != "";
        message = "nixcache.pacmanCache.proxyUrl must be non-empty when nixcache.pacmanCache is enabled.";
      }
    ];

    environment.etc = lib.mkMerge [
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
    ];

    # Only emit `systemd.maskedUnits` when non-empty, so callers whose
    # system-manager schema does not declare it still evaluate cleanly.
    systemd.maskedUnits = lib.mkIf (cfg.maskTimers != [ ]) cfg.maskTimers;
  };
}
