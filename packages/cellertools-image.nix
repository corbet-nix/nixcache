# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/cellertools-image.nix — an OCI image of the released cellertools program (the cache
# operations: bootstrap, push, mirrorpush, fleetsync, fleetmirror). It holds no secret: the
# token and the cache list arrive as mounted files. Runs as nobody; the program is the
# entrypoint, so callers pass the subcommand and its options as args. `name` and `tag` can be
# overridden with `.override`.
{
  dockerTools,
  cacert,
  cellertools,
  name ? "cellertools",
  tag ? cellertools.version,
}:
dockerTools.buildLayeredImage {
  inherit name tag;
  contents = [
    cellertools
    cacert
    dockerTools.fakeNss
  ];
  extraCommands = "mkdir -m 1777 tmp";
  config = {
    Entrypoint = [ "${cellertools}/bin/cellertools" ];
    Env = [ "SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt" ];
    User = "65534:65534";
  };
}
