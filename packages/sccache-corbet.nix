# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/sccache-corbet.nix — the compile-cache wrapper (`ccch/contrib/sccache/sccache-corbet` of ccch).
# Tools are appended to PATH so any toolchain the caller already has on PATH wins.
{
  lib,
  writeScriptBin,
  bash,
  sccache,
  curl,
  coreutils,
  findutils,
  src,
}:
let
  pkg = writeScriptBin "sccache-corbet" ''
    #!${bash}/bin/bash
    export PATH="$PATH:${
      lib.makeBinPath [
        sccache
        curl
        coreutils
        findutils
      ]
    }"
    ${builtins.concatStringsSep "\n" (builtins.tail (lib.splitString "\n" (builtins.readFile src)))}
  '';
in
pkg
// {
  meta = (pkg.meta or { }) // {
    description = "Fail-open compile-cache wrapper around sccache";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    license = lib.licenses.lgpl3Only;
    mainProgram = "sccache-corbet";
    platforms = lib.platforms.linux;
  };
}
