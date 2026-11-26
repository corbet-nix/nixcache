# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/ccch.nix — the cache edge (`ccch`), built from the crate's forge git source with
# `rustPlatform.buildRustPackage` over the committed Cargo.lock (no hand-kept cargoHash).
{
  lib,
  rustPlatform,
  src,
  rev ? "unknown",
}:
let
  manifest = lib.importTOML "${src}/Cargo.toml";
in
rustPlatform.buildRustPackage {
  pname = "ccch";
  inherit (manifest.package) version;
  inherit src;

  cargoLock.lockFile = "${src}/Cargo.lock";

  # The source commit, for image tags (`<version>-<rev>`).
  passthru = { inherit rev; };

  meta = {
    description = manifest.package.description;
    homepage = "https://git.corbet.ch/corbet-infra/ccch";
    license = with lib.licenses; [ lgpl3Only ];
    mainProgram = "ccch";
    platforms = lib.platforms.linux;
  };
}
