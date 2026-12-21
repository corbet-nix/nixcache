# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/celler-image.nix — an OCI image of the Celler cache server. It holds no secret: the
# server configuration, token secret, and backend credentials arrive as mounted files. Runs as
# nobody; `name`, `tag`, and `extraContents` can be overridden with `.override`.
{
  dockerTools,
  cacert,
  celler,
  name ? "celler",
  tag ? celler.version,
  extraContents ? [ ],
}:
dockerTools.buildLayeredImage {
  inherit name tag;
  contents = [
    celler
    cacert
    dockerTools.fakeNss
  ]
  ++ extraContents;
  extraCommands = "mkdir -m 1777 tmp";
  config = {
    Entrypoint = [ "${celler}/bin/cellerd" ];
    Env = [ "SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt" ];
    User = "65534:65534";
  };
}
