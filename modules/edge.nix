# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/edge.nix — `nixcache.edges.<name>`: one cache edge per attribute (endpoint, uploader,
# play, read reports), as the systemd service `ccch-<name>`.
#
# `settings` is the ccch configuration as Nix values (see the ccch README); `edge_id` defaults to the
# attribute name. Secrets never enter the Nix store: list them in `credentials` (handed to the unit
# with LoadCredential) and refer to them in `settings` as `/run/credentials/ccch-<name>.service/<id>`
# (`config.nixcache.edges.<name>.credentialPath "<id>"` builds that path).
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkOption
    types
    mapAttrs'
    nameValuePair
    concatLists
    mapAttrsToList
    ;
  toml = pkgs.formats.toml { };
  edges = config.nixcache.edges;

  edgeModule =
    { name, config, ... }:
    {
      options = {
        package = mkOption {
          type = types.package;
          default = self.packages.${pkgs.stdenv.hostPlatform.system}.ccch;
          defaultText = lib.literalExpression "nixcache.packages.\${system}.ccch";
          description = "The ccch package.";
        };
        settings = mkOption {
          type = toml.type;
          default = { };
          description = "The ccch configuration (TOML as Nix values). Required: store_dir, spool_dir, backend, barrier, bucket, listen.";
        };
        credentials = mkOption {
          type = types.attrsOf types.path;
          default = { };
          example = {
            store = "/run/secrets/s4-cache.ini";
          };
          description = "Secret files handed to the unit (LoadCredential): id = host path. Inside the unit: /run/credentials/ccch-<name>.service/<id>.";
        };
        credentialPath = mkOption {
          type = types.functionTo types.str;
          readOnly = true;
          default = id: "/run/credentials/ccch-${name}.service/${id}";
          description = "Builds the in-unit path of a credential.";
        };
        user = mkOption {
          type = types.str;
          default = "ccch";
        };
        group = mkOption {
          type = types.str;
          default = "ccch";
        };
        serviceConfig = mkOption {
          type = types.attrsOf types.anything;
          default = { };
          description = "Extra systemd [Service] settings for this edge (e.g. a network priority class for its store traffic).";
        };
        configFile = mkOption {
          type = types.path;
          readOnly = true;
          default = toml.generate "ccch-${name}.toml" ({ edge_id = name; } // config.settings);
          description = "The rendered configuration.";
        };
      };
    };

  dirsOf =
    e:
    [
      e.settings.store_dir
      e.settings.spool_dir
    ]
    ++ lib.optional (e.settings ? metrics_file) (dirOf e.settings.metrics_file);
in
{
  imports = [
    (lib.mkRenamedOptionModule [ "services" "ccch" "edges" ] [ "nixcache" "edges" ])
  ];

  options.nixcache.edges = mkOption {
    type = types.attrsOf (types.submodule edgeModule);
    default = { };
    description = "Cache edges on this host, by name.";
  };

  config = lib.mkIf (edges != { }) {
    users.users = lib.mkMerge (
      mapAttrsToList (_: e: {
        ${e.user} = {
          isSystemUser = true;
          inherit (e) group;
        };
      }) edges
    );
    users.groups = lib.mkMerge (mapAttrsToList (_: e: { ${e.group} = { }; }) edges);

    systemd.tmpfiles.rules = concatLists (
      mapAttrsToList (
        _: e: [
          "d ${e.settings.store_dir} 0750 ${e.user} ${e.group} -"
          "d ${e.settings.spool_dir} 0750 ${e.user} ${e.group} -"
        ]
      ) edges
    );

    systemd.services = mapAttrs' (
      name: e:
      nameValuePair "ccch-${name}" {
        description = "ccch cache edge ${name}";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        restartTriggers = [ e.configFile ];
        serviceConfig = {
          ExecStartPre = "${lib.getExe e.package} check-config --config ${e.configFile}";
          ExecStart = "${lib.getExe e.package} serve --config ${e.configFile}";
          User = e.user;
          Group = e.group;
          LoadCredential = mapAttrsToList (id: path: "${id}:${path}") e.credentials;
          Restart = "always";
          RestartSec = 5;
          # The default soft limit of 1024 open files would cap concurrent clients and uploads.
          LimitNOFILE = 524288;
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          ReadWritePaths = dirsOf e ++ map (f: f.path) (e.settings.foreign_cache or [ ]);
        }
        // e.serviceConfig;
      }
    ) edges;
  };
}
