# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/kache-corbet.nix — compiler-cache wrapper (`ccch/contrib/kache/kache-corbet` of ccch).
# Intentionally preserves the caller's PATH so builds that link system libraries keep their own toolchain.
{
  lib,
  writeScriptBin,
  bash,
  kache,
  src,
}:
let
  pkg = writeScriptBin "kache-corbet" ''
    #!${bash}/bin/bash
    export KACHE_BIN="''${KACHE_BIN:-${kache}/bin/kache}"
    ${builtins.concatStringsSep "\n" (builtins.tail (lib.splitString "\n" (builtins.readFile src)))}
  '';
in
pkg
// {
  meta = (pkg.meta or { }) // {
    description = "Compiler-cache wrapper around kache with per-job runtime isolation";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    license = lib.licenses.lgpl3Only;
    mainProgram = "kache-corbet";
    platforms = [ "x86_64-linux" ];
  };
}
