# packages/kache.nix: kache, the third-party compiler cache with our patches, as released by corbet-infra/ccch
# (the product `kache`, tag `kache-v<version>`). The two released programs are fetched by version and checksum; nothing is
# compiled here. The client finds the engine beside itself under the plain name `kache-engine`, so both go into `bin/`.
# To move to a new release: set `version` and take both hashes from the release's SHA256SUMS (`nix hash convert --hash-algo
# sha256 --to sri <hex>`).
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  version = "2.2.0";
  target = "x86_64-unknown-linux-musl";
  base = "https://git.corbet.ch/corbet-infra/ccch/releases/download/kache-v${version}";
  client = fetchurl {
    url = "${base}/kache-v${version}-${target}";
    hash = "sha256-JIYN7z5iU7EYqRpg/N17wHvmgpR1tmCSkOQNT1E54dI=";
  };
  engine = fetchurl {
    url = "${base}/kache-engine-v${version}-${target}";
    hash = "sha256-Q+DYE8qDgfl1wUMmi9viYLUZV/ixYl5if2hYpxJ3114=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "kache";
  inherit version;

  dontUnpack = true;
  dontBuild = true;
  # Static programs: nothing to patch, and stripping would change the released bytes.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 ${client} $out/bin/kache
    install -Dm755 ${engine} $out/bin/kache-engine
    runHook postInstall
  '';

  meta = {
    description = "kache, the compiler cache for Rust and C, with the fleet's patches (released programs)";
    homepage = "https://git.corbet.ch/corbet-infra/ccch";
    mainProgram = "kache";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
