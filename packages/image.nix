# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/image.nix — an OCI image of the edge. It holds no secret: the configuration and every key
# pair arrive as mounted files. Runs as nobody; the store and spool directories are volumes. The tag names the
# ccch commit and the compiler (`<version>-<short rev>-rust<rustc version>`), so two different binaries never share a tag.
{
  dockerTools,
  cacert,
  ccch,
  name ? "ccch",
  tag ? "${ccch.version}-${ccch.rev}-rust${ccch.rustc}",
}:
dockerTools.buildLayeredImage {
  inherit name tag;
  contents = [
    ccch
    cacert
    dockerTools.fakeNss
  ];
  extraCommands = "mkdir -m 1777 tmp";
  config = {
    Entrypoint = [ "${ccch}/bin/ccch" ];
    Cmd = [
      "serve"
      "--config"
      "/etc/ccch/edge.toml"
    ];
    Env = [ "SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt" ];
    User = "65534:65534";
  };
}
