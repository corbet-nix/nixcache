# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/kache-toolchain-reset.nix — drops memoized host-toolchain identity probes
# (`ccch/contrib/kache/kache-toolchain-reset` of ccch).
{
  lib,
  writeScriptBin,
  bash,
  coreutils,
  src,
}:
let
  pkg = writeScriptBin "kache-toolchain-reset" ''
    #!${bash}/bin/bash
    export PATH="$PATH:${lib.makeBinPath [ coreutils ]}"
    ${builtins.concatStringsSep "\n" (builtins.tail (lib.splitString "\n" (builtins.readFile src)))}
  '';
in
pkg
// {
  meta = (pkg.meta or { }) // {
    description = "Drop memoized host-toolchain identity probes from a kache store";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    license = lib.licenses.lgpl3Only;
    mainProgram = "kache-toolchain-reset";
    platforms = lib.platforms.linux;
  };
}
