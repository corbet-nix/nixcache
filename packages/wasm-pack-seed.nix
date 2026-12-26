# SPDX-License-Identifier: MIT OR Apache-2.0
# packages/wasm-pack-seed.nix — wasm-pack wrapper (`ccch/contrib/wasm-pack-seed` of ccch) that
# best-effort pre-seeds wasm-bindgen and wasm-opt into wasm-pack's tool cache from a mirror.
{
  lib,
  writeScriptBin,
  writeText,
  bash,
  wasm-pack,
  curl,
  gnutar,
  gzip,
  xz,
  python3,
  coreutils,
  findutils,
  gawk,
  gnugrep,
  gnused,
  util-linux,
  src,
  ghBase ? null,
}:
let
  siphash = writeText "siphash13.py" (builtins.readFile "${src}/siphash13.py");
  pkg = writeScriptBin "wasm-pack" ''
    #!${bash}/bin/bash
    export PATH="${
      lib.makeBinPath [
        curl
        gnutar
        gzip
        xz
        python3
        coreutils
        findutils
        gawk
        gnugrep
        gnused
        util-linux
      ]
    }''${PATH:+:$PATH}"
    export WASM_PACK_REAL="''${WASM_PACK_REAL:-${wasm-pack}/bin/wasm-pack}"
    export WASM_PACK_SEED_SIPHASH="''${WASM_PACK_SEED_SIPHASH:-${siphash}}"
    ${lib.optionalString (ghBase != null) ''
      if [ -z "''${WASM_PACK_SEED_GH_BASE:-}" ]; then
        export WASM_PACK_SEED_GH_BASE=${lib.escapeShellArg ghBase}
      fi
    ''}
    ${builtins.concatStringsSep "\n" (
      builtins.tail (lib.splitString "\n" (builtins.readFile "${src}/wasm-pack-seed"))
    )}
  '';
in
pkg.overrideAttrs (old: {
  passthru = (old.passthru or { }) // {
    inherit siphash;
  };
  meta = (old.meta or { }) // {
    description = "wasm-pack wrapper with best-effort tool-cache pre-seeding";
    homepage = "https://git.corbet.ch/corbet-forge/cido";
    license = lib.licenses.lgpl3Only;
    mainProgram = "wasm-pack";
    platforms = [ "x86_64-linux" ];
  };
})
