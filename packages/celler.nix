# packages/celler.nix: celler, the Nix binary cache server and client the fleet runs, as released by corbet-infra/ccch
# (the product `celler`, tag `celler-v<version>`). The two released programs are fetched by version and checksum; nothing
# is compiled here. To move to a new release: set `version` and take both hashes from the release's SHA256SUMS
# (`nix hash convert --hash-algo sha256 --to sri <hex>`).
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  version = "0.1.0";
  target = "x86_64-unknown-linux-musl";
  base = "https://git.corbet.ch/corbet-infra/ccch/releases/download/celler-v${version}";
  server = fetchurl {
    url = "${base}/cellerd-v${version}-${target}";
    hash = "sha256-CT82jJjcltPjdjPnoF+oXD1BGIDV3tja/XoPfVI+Ews=";
  };
  client = fetchurl {
    url = "${base}/celler-v${version}-${target}";
    hash = "sha256-aF3zrh9GUOGOToutmF0yyIe+QNf9pgDBHhLhq5xqS2g=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "celler";
  inherit version;

  dontUnpack = true;
  dontBuild = true;
  # Static programs: nothing to patch, and stripping would change the released bytes.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 ${server} $out/bin/cellerd
    install -Dm755 ${client} $out/bin/celler
    runHook postInstall
  '';

  meta = {
    description = "celler, the Nix binary cache server (cellerd) and client (celler), released programs";
    homepage = "https://git.corbet.ch/corbet-infra/ccch";
    mainProgram = "celler";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
