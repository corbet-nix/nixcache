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

  # The source commit and the compiler, for image tags (`<version>-<rev>-rust<rustc version>`): a new
  # compiler makes a new binary, so it makes a new tag.
  passthru = {
    inherit rev;
    rustc = rustPlatform.rust.rustc.version;
  };

  meta = {
    description = manifest.package.description;
    homepage = "https://git.corbet.ch/corbet-infra/ccch";
    license = with lib.licenses; [ lgpl3Only ];
    mainProgram = "ccch";
    platforms = lib.platforms.linux;
  };
}
