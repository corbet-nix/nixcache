# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/ci-cache-profile.nix — builtins-only view over a compile-cache profile specification:
# resolves per-class environment variables (without credentials) and kache S3 endpoints.
{ profile }:
let
  p = profile;
  cls = name: p.classes.${name} or (throw "ci-cache-profile: unknown class ${name}");
in
rec {
  inherit p;
  toolchain = p.toolchain;
  classNames = builtins.attrNames p.classes;
  envFor =
    name:
    let
      c = cls name;
    in
    p.env.all
    // (
      if c.ci_profile then
        (if c.incremental or false then builtins.removeAttrs p.env.ci [ "CARGO_INCREMENTAL" ] else p.env.ci)
      else
        { }
    )
    // (
      if c ? kache_store then
        p.kache.env
        // {
          KACHE_CACHE_DIR = c.kache_store;
        }
        // (if c ? kache_bucket then { } else { KACHE_LOCAL_ONLY = "1"; })
        // (if c.kache_write or false then { KACHE_CORBET_WRITE = "1"; } else { })
        // (if c.kache_readonly or false then { KACHE_REMOTE_READONLY = "1"; } else { })
      else
        { }
    )
    // {
      SCCACHE_BUCKET = p.buckets.${c.bucket};
      SCCACHE_SERVER_PORT = toString c.server_port;
    }
    // (if c ? endpoint then { SCCACHE_ENDPOINT = c.endpoint; } else { });
  endpointFor = name: (cls name).endpoint or p.kache.remote_env.KACHE_S3_ENDPOINT;
}
