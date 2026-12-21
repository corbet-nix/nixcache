# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/celler.nix — `nixcache.celler`: parameterized Celler Nix binary cache server,
# optional SQLite WAL pragma, periodic looping garbage collection (`celler-gc`), and
# periodic `cellertools bootstrap` cache declaration reconciliation (`celler-bootstrap`).
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixcache.celler;
  toml = pkgs.formats.toml { };
  dirs = lib.unique [
    cfg.dataDir
    cfg.storageDir
    cfg.dbDir
  ];
  execStartPre =
    cfg.extraExecStartPre
    ++ lib.optional cfg.sqliteWal "${pkgs.sqlite}/bin/sqlite3 ${cfg.dbDir}/server.db 'PRAGMA journal_mode=WAL;'";
  gcScript = pkgs.writeShellApplication {
    name = "celler-gc";
    runtimeInputs = [
      cfg.package
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];
    text = ''
      for pass in $(seq 1 ${toString cfg.gc.maxPasses}); do
        out=$(cellerd -f /etc/celler/server.toml --mode garbage-collector-once 2>&1) || {
          rc=$?
          printf '%s\n' "$out" >&2
          exit "$rc"
        }
        printf '%s\n' "$out"
        deleted=$(printf '%s\n' "$out" | grep -o 'Deleted [0-9]* orphan chunks' | sed 's/Deleted \([0-9]*\) orphan chunks/\1/' | tail -n 1 || true)
        deleted=''${deleted:-0}
        if [ "$deleted" -lt ${toString cfg.gc.chunkBatchLimit} ]; then
          echo "celler-gc: pass $pass deleted $deleted orphan chunks (< ${toString cfg.gc.chunkBatchLimit}), done."
          break
        fi
        echo "celler-gc: pass $pass deleted $deleted orphan chunks (hit batch limit ${toString cfg.gc.chunkBatchLimit}), continuing..."
      done
    '';
  };
in
{
  options.nixcache.celler = {
    enable = lib.mkEnableOption "the Celler Nix binary cache server";

    package = mkOption {
      type = types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.celler;
      defaultText = lib.literalExpression "nixcache.packages.\${system}.celler";
      description = "The celler package providing cellerd.";
    };

    user = mkOption {
      type = types.str;
      default = "celler";
      description = "System user under which cellerd and celler-gc run.";
    };

    group = mkOption {
      type = types.str;
      default = "celler";
      description = "System group under which cellerd and celler-gc run.";
    };

    dataDir = mkOption {
      type = types.str;
      default = "/var/lib/celler";
      description = "Base directory for Celler storage and optional SQLite metadata.";
    };

    storageDir = mkOption {
      type = types.str;
      default = "${cfg.dataDir}/storage";
      description = "Directory for Celler chunk/object storage.";
    };

    dbDir = mkOption {
      type = types.str;
      default = "${cfg.dataDir}/db";
      description = "Directory for Celler SQLite database files.";
    };

    settings = mkOption {
      type = toml.type;
      default = { };
      description = "Freeform Celler server.toml settings rendered as TOML (listen, api-endpoint, database, storage, jwt, chunking, compression, garbage-collection, etc.).";
    };

    configFile = mkOption {
      type = types.path;
      readOnly = true;
      default = toml.generate "celler-server.toml" cfg.settings;
      description = "Read-only path to the generated server.toml file.";
    };

    sqliteWal = mkOption {
      type = types.bool;
      default = false;
      description = "When true, run sqlite3 PRAGMA journal_mode=WAL on \${dbDir}/server.db in ExecStartPre so concurrent readers do not block on writes.";
    };

    extraExecStartPre = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Extra ExecStartPre commands prepended before the optional SQLite WAL pragma.";
    };

    requiresMountsFor = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "unitConfig.RequiresMountsFor entries so celler.service never writes below an unmounted dataset.";
    };

    serviceConfig = mkOption {
      type = types.attrsOf types.anything;
      default = { };
      description = "Extra systemd [Service] settings merged over the module defaults for celler.service.";
    };

    gc = {
      enable = lib.mkEnableOption "periodic looping Celler garbage collection";

      onCalendar = mkOption {
        type = types.str;
        default = "daily";
        description = "systemd OnCalendar schedule for celler-gc.timer.";
      };

      randomizedDelaySec = mkOption {
        type = types.str;
        default = "1m";
        description = "Randomized delay for celler-gc.timer.";
      };

      maxPasses = mkOption {
        type = types.ints.positive;
        default = 20;
        description = "Maximum number of cellerd --mode garbage-collector-once passes per run.";
      };

      chunkBatchLimit = mkOption {
        type = types.ints.positive;
        default = 65535;
        description = "Batch limit per pass; looping continues while a pass frees at least this many orphan chunks.";
      };

      readWritePaths = mkOption {
        type = types.listOf types.str;
        default = [ cfg.dataDir ];
        description = "ReadWritePaths granted to celler-gc.service.";
      };
    };

    bootstrap = {
      enable = lib.mkEnableOption "periodic Celler cache declaration reconciliation via cellertools bootstrap";

      package = mkOption {
        type = types.package;
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.cellertools;
        defaultText = lib.literalExpression "nixcache.packages.\${system}.cellertools";
        description = "The cellertools package.";
      };

      url = mkOption {
        type = types.str;
        default = "http://127.0.0.1:8080";
        description = "Base URL of the Celler server API.";
      };

      cachesFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "Path to the cache declaration file passed to cellertools bootstrap --caches.";
      };

      instance = mkOption {
        type = types.str;
        default = "";
        description = "Instance name passed to cellertools bootstrap --instance.";
      };

      waitSeconds = mkOption {
        type = types.ints.positive;
        default = 90;
        description = "Seconds to wait for the server to become ready (--wait).";
      };

      adminTokenFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "Host path to the admin token file loaded via LoadCredential as admin-token.";
      };

      after = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Extra systemd units ordered before celler-bootstrap.service.";
      };

      requires = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Extra systemd units required by celler-bootstrap.service.";
      };

      timer = {
        onActiveSec = mkOption {
          type = types.str;
          default = "5min";
          description = "OnActiveSec value for celler-bootstrap.timer.";
        };

        onUnitInactiveSec = mkOption {
          type = types.str;
          default = "1d";
          description = "OnUnitInactiveSec value for celler-bootstrap.timer.";
        };
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        environment.etc."celler/server.toml".source = cfg.configFile;

        users.groups.${cfg.group} = { };
        users.users.${cfg.user} = {
          isSystemUser = true;
          inherit (cfg) group;
          description = "Celler Nix binary cache server";
        };

        systemd.tmpfiles.rules = map (d: "d ${d} 0750 ${cfg.user} ${cfg.group} -") dirs;

        systemd.services.celler = {
          description = "Celler Nix binary cache server";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network.target"
            "local-fs.target"
          ];
          restartTriggers = [ cfg.configFile ];
          unitConfig = lib.optionalAttrs (cfg.requiresMountsFor != [ ]) {
            RequiresMountsFor = cfg.requiresMountsFor;
          };
          serviceConfig =
            lib.optionalAttrs (execStartPre != [ ]) {
              ExecStartPre = execStartPre;
            }
            // {
              ExecStart = "${cfg.package}/bin/cellerd -f ${cfg.configFile}";
              User = cfg.user;
              Group = cfg.group;
              Restart = "on-failure";
              RestartSec = 10;
              ReadWritePaths = dirs;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              NoNewPrivileges = true;
            }
            // cfg.serviceConfig;
        };
      }

      (lib.mkIf cfg.gc.enable {
        systemd.services.celler-gc = {
          description = "Celler looping garbage collector";
          after = [ "celler.service" ];
          wants = [ "celler.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe gcScript;
            User = cfg.user;
            Group = cfg.group;
            ReadWritePaths = cfg.gc.readWritePaths;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
            Nice = 15;
          };
        };

        systemd.timers.celler-gc = {
          description = "Periodic Celler garbage collection";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = cfg.gc.onCalendar;
            RandomizedDelaySec = cfg.gc.randomizedDelaySec;
          };
        };
      })

      (lib.mkIf cfg.bootstrap.enable {
        assertions = [
          {
            assertion = cfg.bootstrap.cachesFile != null;
            message = "nixcache.celler.bootstrap.cachesFile must be set when nixcache.celler.bootstrap.enable is true.";
          }
          {
            assertion = cfg.bootstrap.adminTokenFile != null;
            message = "nixcache.celler.bootstrap.adminTokenFile must be set when nixcache.celler.bootstrap.enable is true.";
          }
          {
            assertion = cfg.bootstrap.instance != "";
            message = "nixcache.celler.bootstrap.instance must be non-empty when nixcache.celler.bootstrap.enable is true.";
          }
        ];

        systemd.services.celler-bootstrap = {
          description = "Reconcile Celler cache declarations via cellertools bootstrap";
          after = [ "celler.service" ] ++ cfg.bootstrap.after;
          wants = [ "celler.service" ];
          requires = cfg.bootstrap.requires;
          wantedBy = [ "celler.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = false;
            ExecStart = "${lib.getExe cfg.bootstrap.package} bootstrap --url ${lib.escapeShellArg cfg.bootstrap.url} --token-file %d/admin-token --caches ${cfg.bootstrap.cachesFile} --instance ${lib.escapeShellArg cfg.bootstrap.instance} --wait ${toString cfg.bootstrap.waitSeconds}";
            LoadCredential = [ "admin-token:${cfg.bootstrap.adminTokenFile}" ];
            DynamicUser = true;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
          };
        };

        systemd.timers.celler-bootstrap = {
          description = "Periodic Celler cache declaration reconciliation";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnActiveSec = cfg.bootstrap.timer.onActiveSec;
            OnUnitInactiveSec = cfg.bootstrap.timer.onUnitInactiveSec;
          };
        };
      })
    ]
  );
}
