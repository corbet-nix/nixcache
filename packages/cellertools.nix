# packages/cellertools.nix: cellertools, the operational tools around a Celler cache (bootstrap, push, mirrorpush, fleetsync, fleetmirror), as
# released by corbet-forge/cido (the product `cellertools`, tag `cellertools-v<version>`). The released program is fetched by version and
# checksum; nothing is compiled here. To move to a new release: set `version` and take the hash from the release's SHA256SUMS
# (`nix hash convert --hash-algo sha256 --to sri <hex>`). cido is a private repository, so the file is fetched by the Nix daemon's builtin
# fetcher, which reads the daemon's netrc-file (a daemon without it gets 401/404).
{
  lib,
  stdenvNoCC,
}:
let
  version = "0.1.0";
  hash = "sha256-F7rpp6pozEpFoRR2Y4Agr1p3CLrl+zjU4JSbLvpZH0g=";
  target = "x86_64-unknown-linux-musl";
  name = "cellertools-v${version}-${target}";
  url = "https://git.corbet.ch/corbet-forge/cido/releases/download/cellertools-v${version}/${name}";
  program = derivation {
    inherit name url;
    urls = [ url ];
    builder = "builtin:fetchurl";
    system = "builtin";
    outputHashMode = "flat";
    outputHash = hash;
    unpack = false;
    preferLocalBuild = true;
    impureEnvVars = [ "http_proxy" "https_proxy" "ftp_proxy" "all_proxy" "no_proxy" ];
  };
in
stdenvNoCC.mkDerivation {
  pname = "cellertools";
  inherit version;

  dontUnpack = true;
  dontBuild = true;
  # A static program: nothing to patch, and stripping would change the released bytes.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 ${program} $out/bin/cellertools
    runHook postInstall
  '';

  meta = {
    description = "cellertools, the tools that bootstrap, fill and mirror a Celler cache, released program";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    mainProgram = "cellertools";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
