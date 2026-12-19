# packages/celler.nix: celler, the Nix binary cache server and client the fleet runs, as released by corbet-forge/cido
# (the product `celler`, tag `celler-v<version>`). The two released programs are fetched by version and checksum; nothing
# is compiled here. To move to a new release: set `version` and take both hashes from the release's SHA256SUMS
# (`nix hash convert --hash-algo sha256 --to sri <hex>`). cido is a private repository, so the files are fetched by the Nix daemon's builtin
# fetcher, which reads the daemon's netrc-file (a daemon without it gets 401/404).
{
  lib,
  stdenvNoCC,
}:
let
  version = "0.1.1";
  hashes = {
    server = "sha256-tLbY732sUPRcCacXLwnh27bsm+vBkS5xKTfMitT898A=";
    client = "sha256-WjUdzwNxUoaa+Jlg5n5SwjRG8sbBzoLHVPNqFskGaBo=";
  };
  target = "x86_64-unknown-linux-musl";
  base = "https://git.corbet.ch/corbet-forge/cido/releases/download/celler-v${version}";
  fetchRelease =
    name: hash:
    let
      url = "${base}/${name}";
    in
    derivation {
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
  server = fetchRelease "cellerd-v${version}-${target}" hashes.server;
  client = fetchRelease "celler-v${version}-${target}" hashes.client;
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
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    mainProgram = "celler";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
