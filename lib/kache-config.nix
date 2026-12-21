# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/kache-config.nix — render a class kache TOML configuration (KACHE_CONFIG) from a
# compile-cache profile, store volume size, and shared kache policy. Credentials stay out of
# the generated file (passed via AWS_SHARED_CREDENTIALS_FILE and the named profile).
{
  pkgs,
  profile,
  class,
  volumeBytes,
  policy ? null,
  runtimeDir ? null,
  fallback ? null,
}:
let
  kachePolicy = if policy != null then policy else import ./kache-policy.nix { inherit (pkgs) lib; };
  prof = import ./ci-cache-profile.nix { inherit profile; };
  floorBytes = kachePolicy.recoveryFloor volumeBytes;
  c = prof.p.classes.${class};
  k = prof.p.kache;
in
pkgs.writeText "kache-${class}.toml" (
  "[cache]\n"
  + pkgs.lib.optionalString (fallback != "") ''
    fallback = "${if fallback == null then k.env.KACHE_FALLBACK else fallback}"
  ''
  + pkgs.lib.optionalString (runtimeDir != null) ''
    runtime_dir = "${runtimeDir}"
  ''
  + ''
    daemon_idle_timeout_secs = 600
    prefetch_enabled = ${if c.kache_prefetch or true then "true" else "false"}
    auto_recover_min_free_bytes = ${toString floorBytes}
  ''
  + pkgs.lib.concatStrings (
    pkgs.lib.mapAttrsToList (name: val: "${name} = ${val}\n") kachePolicy.policy
  )
  + ''

    [cache.remote]
    type = "s3"
    bucket = "${k.buckets.${c.kache_bucket}}"
    endpoint = "${prof.endpointFor class}"
    region = "${k.remote_env.KACHE_S3_REGION}"
  ''
  + pkgs.lib.optionalString (c ? kache_profile) ''
    profile = "${c.kache_profile}"
  ''
)
