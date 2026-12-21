# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/nix-cache.nix — system-manager module writing signed Nix binary-cache
# client configuration to /etc/nix/nix.custom.conf.
{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixcache.nixCache;
in
{
  options.nixcache.nixCache = {
    enable = lib.mkEnableOption "signed Nix binary-cache client configuration (/etc/nix/nix.custom.conf)";
    substituters = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Ordered list of binary cache URLs (deduplicated).";
    };
    trustedPublicKeys = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Ordered list of public keys corresponding to `substituters` (deduplicated).";
    };
    extraExperimentalFeatures = mkOption {
      type = types.listOf types.str;
      default = [
        "nix-command"
        "flakes"
      ];
      description = "Extra experimental features, appended via `extra-experimental-features =` (never replacing platform defaults).";
    };
    connectTimeout = mkOption {
      type = types.nullOr types.ints.positive;
      default = null;
      description = "Optional `connect-timeout` in seconds.";
    };
    replaceExisting = mkOption {
      type = types.bool;
      default = true;
      description = "Passed to `environment.etc.\"nix/nix.custom.conf\".replaceExisting`.";
    };
    headerComment = mkOption {
      type = types.str;
      default = "# Managed by nixcache systemManagerModules.nixCache.";
      description = "Comment line written at the top of `/etc/nix/nix.custom.conf` (empty string for none).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."nix/nix.custom.conf" = {
      inherit (cfg) replaceExisting;
      text =
        let
          substituters = lib.unique cfg.substituters;
          keys = lib.unique cfg.trustedPublicKeys;
          features = lib.unique cfg.extraExperimentalFeatures;
        in
        lib.optionalString (cfg.headerComment != "") "${cfg.headerComment}\n"
        + lib.optionalString (
          features != [ ]
        ) "extra-experimental-features = ${lib.concatStringsSep " " features}\n"
        + lib.optionalString (
          substituters != [ ]
        ) "extra-substituters = ${lib.concatStringsSep " " substituters}\n"
        + lib.optionalString (keys != [ ]) "extra-trusted-public-keys = ${lib.concatStringsSep " " keys}\n"
        + lib.optionalString (
          cfg.connectTimeout != null
        ) "connect-timeout = ${toString cfg.connectTimeout}\n";
    };
  };
}
