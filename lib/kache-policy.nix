# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/kache-policy.nix — shared kache cache policy keys, volume free-space floor rule,
# and host-layer configuration (/etc/kache/config.toml).
{
  lib,
  explainMiss ? false,
  extraPolicy ? { },
}:
let
  GiB = 1024 * 1024 * 1024;
  # Free-space floor: the lower of 5 % of the store volume and 100 GiB.
  # Below this floor kache auto-GC evicts only cold store entries while leaving targets untouched.
  recoveryFloor = volumeBytes: lib.min (volumeBytes / 20) (100 * GiB);
  policy = {
    auto_clean_orphaned_targets = "false";
    auto_clean_idle_targets_days = "0";
    auto_clean_unused_units_days = "0";
    # A cache never deletes build work: every cleaner of the binary is named off (2.5.1 switches the outdated-unit one on by default).
    auto_clean_outdated_units = "false";
    auto_clean_superseded_executables = "0";
    clean_incremental = "false";
    auto_recover_targets = "false";
    local_max_size = ''"1536GiB"'';
    # No age rule: a cache deletes only when too much is stored (below the floor), the least valuable first.
    gc_max_age_hours = "0";
    demand_timeout_secs = "30";
    adaptive_incremental = "true";
    seed_incremental = "true";
  }
  // extraPolicy;
in
{
  inherit policy recoveryFloor;
  hostConfig = ''
    # kache host layer (/etc/kache/config.toml): read beneath every kache config on this host,
    # so a process whose own config omits a policy key never falls back to deletion defaults.
    [cache]
  ''
  + lib.optionalString explainMiss "explain_miss = true\n"
  + lib.concatStrings (lib.mapAttrsToList (k: v: "${k} = ${v}\n") policy);
}
