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
  # The repository holds three products (the edge, the kache and celler releases) and their scripts, workflows and docs. Only the files
  # cargo reads belong to this package: a change anywhere else (a release script, the README, a workflow) is the same derivation.
  edgeSrc = lib.sources.cleanSourceWith {
    inherit src;
    name = "ccch-source";
    filter =
      path: _type:
      let
        rel = lib.removePrefix "${toString src}/" (toString path);
      in
      rel == "Cargo.toml" || rel == "Cargo.lock" || rel == "src" || lib.hasPrefix "src/" rel;
  };
  manifest = lib.importTOML "${edgeSrc}/Cargo.toml";
in
rustPlatform.buildRustPackage {
  pname = "ccch";
  inherit (manifest.package) version;
  src = edgeSrc;

  cargoLock.lockFile = "${edgeSrc}/Cargo.lock";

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
