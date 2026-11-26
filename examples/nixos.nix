# SPDX-License-Identifier: MIT OR Apache-2.0
# An edge and the sweeper on one host (also the module check of flake.nix).
{ config, ... }:
let
  site = config.services.ccch.edges.site;
in
{
  services.ccch.edges.site = {
    credentials = {
      store = "/run/secrets/store.ini";
      writer = "/run/secrets/writer.ini";
    };
    settings = {
      listen = [ "127.0.0.1:7090" ];
      store_dir = "/var/lib/ccch/store";
      spool_dir = "/var/lib/ccch/spool";
      backend = {
        endpoint = "https://s3.example.org";
        region = "eu-example-1";
        bucket = "cache";
        credentials_file = site.credentialPath "store";
      };
      # Keep free the lower of 5 % and 100 GiB.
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
        {
          name = "sccache-trusted";
          prefix = "sccache/trusted/";
          class = "build-trusted";
          anonymous_read = true;
        }
      ];
      credential = [
        {
          file = site.credentialPath "writer";
          write = [
            "kache-trusted"
            "sccache-trusted"
          ];
        }
      ];
    };
  };

  services.ccch.sweep = {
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
      bucket = site.settings.bucket;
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
