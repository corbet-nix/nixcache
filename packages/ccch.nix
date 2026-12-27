# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/ccch.nix — the cache edge (`ccch`), as released by corbet-forge/cido (product `ccch`,
# tag `ccch-v<version>`). The static x86_64 Linux binary is fetched by version and checksum;
# nothing is compiled here. To move to a new release: set `version` and take the hash from the
# release's SHA256SUMS (`nix hash convert --hash-algo sha256 --to sri <hex>`).
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  version = "0.1.2";
  target = "x86_64-unknown-linux-musl";
  program = fetchurl {
    url = "https://git.corbet.ch/corbet-forge/cido/releases/download/ccch-v${version}/ccch-v${version}-${target}";
    hash = "sha256-wh2w8SG3XymNK+0Nb7bwQ0WKM9AwUbnIPP5882P0R7w=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "ccch";
  inherit version;

  dontUnpack = true;
  dontBuild = true;
  # Static program: nothing to patch, and stripping would change the released bytes.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 ${program} $out/bin/ccch
    runHook postInstall
  '';

  meta = {
    description = "The cache edge: hot copies of one S3 object store, one eviction play for every cache level (released program)";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    license = with lib.licenses; [ lgpl3Only ];
    mainProgram = "ccch";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
