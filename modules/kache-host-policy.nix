# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/kache-host-policy.nix — system-manager module writing kache's host layer
# (/etc/kache/config.toml) so processes with older or partial configs inherit the host policy.
{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  mkKachePolicy = import ../lib/kache-policy.nix;
  cfg = config.nixcache.kacheHostPolicy;
in
{
  options.nixcache.kacheHostPolicy = {
    enable = lib.mkEnableOption "kache host-layer policy (/etc/kache/config.toml)";
    explainMiss = mkOption {
      type = types.bool;
      default = false;
      description = "Enable kache miss diagnostics (explain_miss = true) in the host layer.";
    };
    extraPolicy = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Additional or overriding [cache] policy key/value pairs (TOML value strings).";
    };
    text = mkOption {
      type = types.str;
      default =
        (mkKachePolicy {
          inherit lib;
          inherit (cfg) explainMiss extraPolicy;
        }).hostConfig;
      defaultText = lib.literalExpression "(mkKachePolicy { inherit lib; inherit (config.nixcache.kacheHostPolicy) explainMiss extraPolicy; }).hostConfig";
      description = "Rendered /etc/kache/config.toml content; defaults to mkKachePolicy's hostConfig.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."kache/config.toml".text = cfg.text;
  };
}
