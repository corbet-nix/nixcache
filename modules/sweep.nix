# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/sweep.nix — `nixcache.sweep`: the store sweeper, a oneshot on a timer. Run exactly
# one per store bucket (it is the only holder of delete rights on the store).
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types mapAttrsToList;
  cfg = config.nixcache.sweep;
  toml = pkgs.formats.toml { };
  configFile = toml.generate "ccch-sweep.toml" ({ edge_id = "sweep"; } // cfg.settings);
in
{
  imports = [
    (lib.mkRenamedOptionModule [ "services" "ccch" "sweep" ] [ "nixcache" "sweep" ])
  ];

  options.nixcache.sweep = {
    enable = lib.mkEnableOption "the ccch store sweeper";
    package = mkOption {
      type = types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.ccch;
      defaultText = lib.literalExpression "nixcache.packages.\${system}.ccch";
    };
    settings = mkOption {
      type = toml.type;
      default = { };
      description = "The ccch configuration with a [sweep] section (store_dir/spool_dir are required by the format but unused).";
    };
    credentials = mkOption {
      type = types.attrsOf types.path;
      default = { };
      description = "Secret files (LoadCredential): id = host path; in the unit /run/credentials/ccch-sweep.service/<id>.";
    };
    onCalendar = mkOption {
      type = types.str;
      default = "daily";
      description = "When the sweeper runs (systemd OnCalendar).";
    };
    dryRun = mkOption {
      type = types.bool;
      default = false;
      description = "Decide and report only.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.ccch-sweep = {
      description = "ccch store sweeper";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe cfg.package} sweep --config ${configFile}${lib.optionalString cfg.dryRun " --dry-run"}";
        DynamicUser = true;
        LoadCredential = mapAttrsToList (id: path: "${id}:${path}") cfg.credentials;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = lib.optional (cfg.settings ? metrics_file) (dirOf cfg.settings.metrics_file);
      };
    };
    systemd.timers.ccch-sweep = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
        RandomizedDelaySec = "15m";
      };
    };
  };
}
