# SPDX-License-Identifier: MIT OR Apache-2.0
# Parameterized nginx / Angie reverse-proxy cache and prometheus-nginxlog-exporter generator.
# ONE generator, three outputs:
#   backend   dev-proxy on node a: nginx that keeps IMMUTABLE artifacts as a plain file tree (proxy_store) and caches
#             MUTABLE indexes briefly; origin = the real upstream registries.
#   front     the public hot tier on nodes a and b: nginx proxy_cache of finished objects on the node's NVMe in front of
#             the backend of each kind (node b does not cache kinds whose hot.b is false).
#   srv       the local replica: the same tree plus the same index cache, origin = the upstream fronts (relay mode:
#             the answer is already rewritten to the cache names, so nothing is rewritten here).
# Pure text: needs nothing but nixpkgs lib and the caller's catalog (`cat`).
{
  lib,
  cat,
  rust ? null,
  followGateway ? null,
  sysCa ? "/etc/ssl/certs/ca-certificates.crt",
}:
let
  domain = cat.domain;
  host = kind: "${kind}.${domain}";
  kinds = cat.kinds;
  devKinds = lib.filterAttrs (_: k: k.backend == "dev-proxy") kinds;

  immutableHeader = ''add_header Cache-Control "public, max-age=31536000, immutable" always;'';
  mutableHeader = ''add_header Cache-Control "public, max-age=300" always;'';

  # Every hop verifies the peer: the registries (origin) and the upstream fronts (relay) both present public WebPKI certificates.
  verify = ''
    proxy_ssl_verify on;
    proxy_ssl_verify_depth 3;
    proxy_ssl_trusted_certificate ${sysCa};
  '';

  # How a route reaches its origin. Origin mode names the real upstream host and rebuilds the URI; relay mode sends the
  # request unchanged to the upstream fronts with the kind's own cache name (the `fra` upstream group, set by the role).
  pass =
    {
      mode,
      upHost,
      upUri ? "$uri",
    }:
    if mode == "origin" then
      ''
        set $o_host ${upHost};
        set $o_uri ${upUri};
        proxy_pass https://$o_host$o_uri$is_args$args;
        proxy_set_header Host ${upHost};
        proxy_ssl_server_name on;
        proxy_ssl_name ${upHost};
        ${verify}
      ''
    else
      ''
        proxy_pass https://fra;
        proxy_set_header Host $host;
        proxy_ssl_server_name on;
        proxy_ssl_name $host;
        ${verify}
      '';

  # Resilience: a cache node that is down must never fail a build. Every dev kind has a named
  # location that sends the SAME request straight to the real upstream (the origin the dev-proxy would have fetched), and the
  # front/srv relay locations fall into it on 5xx. `proxy_intercept_errors on` + `error_page ... = @direct_<kind>` also turns an
  # upstream 504 into one retry instead of a failed job. Only GET/HEAD dev kinds get it: a write kind
  # (nix, sccache, oci) must never be retried against a different backend.
  #
  # Host and path map: most registries use the same path as the cache name; crates splits index vs .crate and pypi splits the
  # simple index (pypi.org) from the files (files.pythonhosted.org). The maps live once, in the http block (`common`).
  directSpec = {
    crates = {
      host = "$direct_crates_host";
      uri = "$direct_crates_uri";
    };
    rust = {
      host = "static.rust-lang.org";
      uri = "$uri";
    };
    npm = {
      host = "registry.npmjs.org";
      uri = "$uri";
    };
    pypi = {
      host = "$direct_pypi_host";
      uri = "$uri";
    };
    go = {
      host = "proxy.golang.org";
      uri = "$uri";
    };
    typst = {
      host = "packages.typst.org";
      uri = "$uri";
    };
    jsr = {
      host = "jsr.io";
      uri = "$uri";
    };
    gh = {
      host = "github.com";
      uri = "$uri";
    };
    crs = {
      host = "crs.aztec-cdn.foundation";
      uri = "$uri";
    };
    tor = {
      host = "dist.torproject.org";
      uri = "$uri";
    };
  };
  directMaps = ''
    map $uri $direct_crates_host { default static.crates.io; ~^/index/ index.crates.io; }
    map $uri $direct_crates_uri { default $uri; ~^/index/(?<ipath>.+)$ /$ipath; }
    map $uri $direct_pypi_host { default pypi.org; ~^/packages/ files.pythonhosted.org; }
  '';
  directFor =
    kind:
    let
      d = directSpec.${kind};
    in
    ''
      # ${kind}: the cache tier is unreachable; answer from the real upstream (no cache, correct bytes)
      location @direct_${kind} {
        proxy_http_version 1.1;
        proxy_set_header Accept-Encoding "";
        proxy_set_header Host ${d.host};
        proxy_ssl_server_name on;
        proxy_ssl_name ${d.host};
        ${verify}
        proxy_pass https://${d.host}${d.uri}$is_args$args;
      }
    '';

  # Ranged immutable: the client asks for the whole object as a closed Range and requires 206 (CRS
  # fetch). proxy_store never keeps a 206, and the CDN does not serve a plain full GET for that file, so this
  # route caches the 206 itself: the key carries the Range, the TTL is long, and a later identical request is
  # a hit. A non-Range request is a separate key and still passes through to the origin.
  ranged =
    {
      mode,
      loc,
      upHost,
      upUri ? "$uri",
      fallback ? null,
      ttl ? "365d",
    }:
    ''
      location ${loc} {
        ${pass { inherit mode upHost upUri; }}
        ${lib.optionalString (fallback != null) ''
          proxy_intercept_errors on;
          error_page 500 502 503 504 = ${fallback};
        ''}
        proxy_http_version 1.1;
        proxy_set_header Accept-Encoding "";
        # nginx strips a client Range when it caches; without this the CDN is asked for the whole 3.2 GiB file
        # (which it does not serve) and nothing is stored. With it the 206 itself is cached under the Range key.
        proxy_set_header Range $http_range;
        proxy_cache idx;
        proxy_cache_key "$uri|$http_range";
        proxy_cache_valid 200 206 ${ttl};
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating http_502 http_503 http_504;
        proxy_ignore_headers Cache-Control Expires X-Accel-Expires Set-Cookie Vary;
        proxy_hide_header Cache-Control;
        ${immutableHeader}
      }
    '';

  # Immutable: served from the tree when present, else fetched once and stored (rename is atomic, so a half file is never served).
  # `fallback` (relay/front only): a named location that gets the request when the origin answers 5xx; origin mode passes null.
  immutable =
    {
      tree,
      mode,
      name,
      loc,
      upHost,
      upUri ? "$uri",
      fallback ? null,
    }:
    ''
      location ${loc} {
        root ${tree};
        ${immutableHeader}
        try_files $uri @${name};
      }
      location @${name} {
        root ${tree};
        proxy_store on;
        proxy_store_access user:rw group:rw all:r;
        proxy_temp_path ${tree}/.tmp;
        proxy_http_version 1.1;
        proxy_set_header Accept-Encoding "";
        ${
          if fallback == null then
            "proxy_intercept_errors off;"
          else
            ''
              proxy_intercept_errors on;
              error_page 500 502 503 504 = ${fallback};
            ''
        }
        ${pass { inherit mode upHost upUri; }}
        ${immutableHeader}
      }
    '';

  # Mutable: cached for five minutes, revalidated, stale on upstream trouble. Accept is in the key (npm corgi vs full
  # packument, PyPI JSON vs HTML). `rewrites` are sub_filter pairs (origin mode only). `fallback`: see immutable.
  mutable =
    {
      mode,
      loc,
      upHost,
      upUri ? "$uri",
      rewrites ? [ ],
      fallback ? null,
    }:
    ''
      location ${loc} {
        ${pass { inherit mode upHost upUri; }}
        ${lib.optionalString (fallback != null) ''
          proxy_intercept_errors on;
          error_page 500 502 503 504 = ${fallback};
        ''}
        proxy_http_version 1.1;
        proxy_cache idx;
        proxy_cache_key "$host$uri$is_args$args|$http_accept";
        proxy_cache_valid 200 5m;
        proxy_cache_valid 404 1m;
        proxy_cache_revalidate on;
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
        proxy_ignore_headers Cache-Control Expires X-Accel-Expires Set-Cookie;
        proxy_hide_header Cache-Control;
        ${mutableHeader}
        ${lib.optionalString (mode == "origin" && rewrites != [ ]) ''
          proxy_set_header Accept-Encoding "";
          sub_filter_once off;
          sub_filter_types application/json application/vnd.npm.install-v1+json application/vnd.pypi.simple.v1+json application/vnd.pypi.simple.v1+html;
          ${lib.concatMapStringsSep "\n        " (r: "sub_filter '${r.from}' '${r.to}';") rewrites}
        ''}
        ${lib.optionalString (
          mode == "origin" && rewrites == [ ]
        ) ''proxy_set_header Accept-Encoding "";''}
      }
    '';

  # The same body under a named location, for the Rust release pin: a front without a pin yet keeps reading upstream's
  # mutable manifest (error_page 404 = @name), exactly as it did before the pin existed.
  namedMutable =
    {
      mode,
      name,
      upHost,
    }:
    ''
      location @${name} {
        ${pass { inherit mode upHost; }}
        proxy_http_version 1.1;
        proxy_cache idx;
        proxy_cache_key "$host$uri$is_args$args|$http_accept";
        proxy_cache_valid 200 1m;
        proxy_cache_revalidate on;
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
        proxy_ignore_headers Cache-Control Expires X-Accel-Expires Set-Cookie;
        proxy_hide_header Cache-Control;
        ${mutableHeader}
      }
    '';

  # Per kind: the routes. Order does not matter (nginx picks regex by order, so the immutable regexes come first).
  # `rustPin` is a directory holding the fleet's channel manifest pair; when given, the rust kind
  # serves the PIN instead of upstream's mutable manifest, so no store can see a release the producer has not warmed.
  # `nightlyPin` is the nightly pin directory of the same producer (the dated manifest, its sha256 and `nightly-pin`);
  # when given, the rust kind serves that dated pair under the rolling nightly name too, so even a `rustup update nightly`
  # installs the date the producer has warmed instead of whatever upstream calls nightly right now.
  routes =
    {
      tree,
      mode,
      rustPin ? null,
      nightlyPin ? null,
    }:
    let
      # Relay mode (srv) reads the upstream fronts; a dead front must not fail a build, so every dev kind falls through to
      # its @direct_<kind> location. Origin mode (dev-proxy) is already the real upstream: no fallback.
      fb = kind: if (mode == "relay" && devKinds ? ${kind}) then "@direct_${kind}" else null;
      # The pinned pair. Exact locations win over `location /` below, so rustup receives the producer's manifest and not the
      # upstream one; both URLs point into the same release directory. A pin that is not there yet (first landing, or a
      # producer that has not published) falls through to the mutable route: the fleet then behaves as before, on upstream's
      # rolling stable. The blocks are only rendered with a pin, so a backend (origin) config is byte-identical to before.
      pinBlock = lib.optionalString (rust != null && rustPin != null) ''
        location = /dist/${rust.manifest} {
          alias ${rustPin}/${rust.manifest};
          default_type text/plain;
          add_header Cache-Control "no-cache" always;
          error_page 404 = @rust_stable;
        }
        location = /dist/${rust.manifest}.sha256 {
          alias ${rustPin}/${rust.manifest}.sha256;
          default_type text/plain;
          add_header Cache-Control "no-cache" always;
          error_page 404 = @rust_stable_sha;
        }
      '';
      pinFallback = lib.optionalString (rust != null && rustPin != null) ''
        ${namedMutable {
          inherit mode;
          name = "rust_stable";
          upHost = "static.rust-lang.org";
        }}
        ${namedMutable {
          inherit mode;
          name = "rust_stable_sha";
          upHost = "static.rust-lang.org";
        }}
      '';
      # The nightly pin of the same producer: the rolling NAME serves the producer's DATED manifest (a byte copy of the
      # immutable dist/<date>/channel-rust-nightly.toml), and channel-rust-nightly-pin names the toolchain to install.
      # A missing pin answers 404 for the pin file (a consumer then does nothing) and falls back to upstream for the
      # manifest pair (first landing).
      nightlyBlock = lib.optionalString (rust != null && nightlyPin != null) ''
        location = /dist/${rust.nightlyManifest} {
          alias ${nightlyPin}/${rust.nightlyManifest};
          default_type text/plain;
          add_header Cache-Control "no-cache" always;
          error_page 404 = @rust_nightly;
        }
        location = /dist/${rust.nightlyManifest}.sha256 {
          alias ${nightlyPin}/${rust.nightlyManifest}.sha256;
          default_type text/plain;
          add_header Cache-Control "no-cache" always;
          error_page 404 = @rust_nightly_sha;
        }
        location = /dist/channel-rust-nightly-pin {
          alias ${nightlyPin}/${rust.nightlyPinFile};
          default_type text/plain;
          add_header Cache-Control "no-cache" always;
        }
      '';
      nightlyFallback = lib.optionalString (rust != null && nightlyPin != null) ''
        ${namedMutable {
          inherit mode;
          name = "rust_nightly";
          upHost = "static.rust-lang.org";
        }}
        ${namedMutable {
          inherit mode;
          name = "rust_nightly_sha";
          upHost = "static.rust-lang.org";
        }}
      '';
    in
    {
      crates = ''
        location = /index/config.json {
          default_type application/json;
          ${mutableHeader}
          return 200 '{"dl":"https://${host "crates"}/crates/{crate}/{crate}-{version}.crate","api":"https://crates.io"}';
        }
        ${immutable {
          tree = "${tree}/crates";
          inherit mode;
          name = "crates_f";
          loc = "~ ^/crates/[^/]+/[^/]+\\.crate$";
          upHost = "static.crates.io";
          fallback = fb "crates";
        }}
        ${mutable {
          inherit mode;
          loc = "~ ^/index/(?<ipath>.+)$";
          upHost = "index.crates.io";
          upUri = "/$ipath";
          fallback = fb "crates";
        }}
      '';
      rust =
        pinBlock
        + nightlyBlock
        + ''
          ${immutable {
            tree = "${tree}/rust";
            inherit mode;
            name = "rust_f";
            loc = "~ ^/dist/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/";
            upHost = "static.rust-lang.org";
            fallback = fb "rust";
          }}
          ${mutable {
            inherit mode;
            loc = "/";
            upHost = "static.rust-lang.org";
            fallback = fb "rust";
          }}
        ''
        + pinFallback
        + nightlyFallback;
      npm = ''
        ${immutable {
          tree = "${tree}/npm";
          inherit mode;
          name = "npm_f";
          loc = "~ ^/(@[^/]+/)?[^/]+/-/[^/]+\\.tgz$";
          upHost = "registry.npmjs.org";
          fallback = fb "npm";
        }}
        ${mutable {
          inherit mode;
          loc = "/";
          upHost = "registry.npmjs.org";
          rewrites = [
            {
              from = "https://registry.npmjs.org/";
              to = "https://${host "npm"}/";
            }
          ];
          fallback = fb "npm";
        }}
      '';
      pypi = ''
        ${immutable {
          tree = "${tree}/pypi";
          inherit mode;
          name = "pypi_f";
          loc = "/packages/";
          upHost = "files.pythonhosted.org";
          fallback = fb "pypi";
        }}
        ${mutable {
          inherit mode;
          loc = "/";
          upHost = "pypi.org";
          rewrites = [
            {
              from = "https://files.pythonhosted.org/";
              to = "https://${host "pypi"}/";
            }
          ];
          fallback = fb "pypi";
        }}
      '';
      go = ''
        ${immutable {
          tree = "${tree}/go";
          inherit mode;
          name = "go_f";
          loc = "~ /@v/[^/]+\\.(info|mod|zip)$";
          upHost = "proxy.golang.org";
          fallback = fb "go";
        }}
        ${mutable {
          inherit mode;
          loc = "/";
          upHost = "proxy.golang.org";
          fallback = fb "go";
        }}
      '';
      typst = ''
        ${immutable {
          tree = "${tree}/typst";
          inherit mode;
          name = "typst_f";
          loc = "~ ^/preview/[^/]+\\.tar\\.gz$";
          upHost = "packages.typst.org";
          fallback = fb "typst";
        }}
        ${mutable {
          inherit mode;
          loc = "/";
          upHost = "packages.typst.org";
          fallback = fb "typst";
        }}
      '';
      # JSR (deno): the files of a published version and its per-version metadata are immutable; the package's meta.json (the version list) is the mutable index.
      jsr = ''
        ${immutable {
          tree = "${tree}/jsr";
          inherit mode;
          name = "jsr_f";
          loc = "~ ^/@[^/]+/[^/]+/(?:[0-9][^/]*_meta\\.json|[0-9][^/]*/.+)$";
          upHost = "jsr.io";
          fallback = fb "jsr";
        }}
        ${mutable {
          inherit mode;
          loc = "/";
          upHost = "jsr.io";
          fallback = fb "jsr";
        }}
      '';
      # Aztec CRS: two immutable files per pinned circuit size (g1_compressed.dat is fetched with a closed full-file
      # Range; g2.dat is 128 B). proxy_store cannot keep a 206 and the CDN does not serve a plain full GET,
      # so the ranged helper caches the 206 under a Range-keyed entry (long TTL) instead.
      crs = ''
        ${ranged {
          inherit mode;
          loc = "~ ^/[^/]+\\.dat$";
          upHost = "crs.aztec-cdn.foundation";
          fallback = fb "crs";
        }}
      '';
      # dist.torproject.org source tarballs: versioned file names, immutable.
      tor = ''
        ${immutable {
          tree = "${tree}/tor";
          inherit mode;
          name = "tor_f";
          loc = "~ ^/tor-[0-9][^/]*\\.tar\\.(gz|xz)$";
          upHost = "dist.torproject.org";
          fallback = fb "tor";
        }}
      '';
      # GitHub release assets: the download URL answers 302 to the object store; follow it here, store the final file.
      gh =
        if mode == "origin" then
          ''
            location ~ ^/[^/]+/[^/]+/releases/download/[^/]+/[^/]+$ {
              root ${tree}/gh;
              ${immutableHeader}
              try_files $uri @gh_f;
            }
            location @gh_f {
              root ${tree}/gh;
              proxy_store on;
              proxy_store_access user:rw group:rw all:r;
              proxy_temp_path ${tree}/gh/.tmp;
              proxy_http_version 1.1;
              proxy_set_header Accept-Encoding "";
              proxy_intercept_errors on;
              error_page 301 302 303 307 308 = @gh_follow;
              set $o_host github.com;
              proxy_pass https://$o_host$uri;
              proxy_set_header Host github.com;
              proxy_ssl_server_name on;
              proxy_ssl_name github.com;
              ${verify}
              ${immutableHeader}
            }
            location @gh_follow {
              root ${tree}/gh;
              proxy_store on;
              proxy_store_access user:rw group:rw all:r;
              proxy_temp_path ${tree}/gh/.tmp;
              proxy_http_version 1.1;
              proxy_set_header Accept-Encoding "";
              set $gh_loc $upstream_http_location;
              proxy_pass $gh_loc;
              proxy_ssl_server_name on;
              ${verify}
              ${immutableHeader}
            }
          ''
        else
          ''
            ${immutable {
              tree = "${tree}/gh";
              inherit mode;
              name = "gh_f";
              loc = "~ ^/[^/]+/[^/]+/releases/download/[^/]+/[^/]+$";
              upHost = "github.com";
              fallback = fb "gh";
            }}
          '';
    };

  # Request counts for cache-hit telemetry: with `metricsLog` = host:port, every request is one syslog line to the
  # prometheus-nginxlog-exporter on that loopback address (exporterConfig below), never a file. The line carries only aggregated fields: the kind (Host), the result
  # (hit/stale/revalidated/miss from the proxy cache, local = served without an upstream: a file of the tree or a direct answer, upstream = passed through), the request
  # kind (narinfo/nar/api for Celler, the sccache bucket, OCI manifest/blob), the status class and the method. Nix: a narinfo 2xx is a substitution hit, a 4xx a miss;
  # sccache: a GET 2xx is a compile-cache hit, a 4xx a miss.
  metricsMaps = ''
    map "$upstream_cache_status:$upstream_addr" $cf_result {
      default upstream;
      "~^HIT:" hit;
      "~^(STALE|UPDATING):" stale;
      "~^REVALIDATED:" revalidated;
      "~^(MISS|EXPIRED|BYPASS):" miss;
      ":" local;
    }
    map $uri $cf_kind {
      default other;
      "~\\.narinfo$" narinfo;
      "~/nar/" nar;
      "~^/_api/" api;
      "~^/sccache-trusted/" trusted;
      "~^/sccache-ci/" ci;
      "~^/v2/.+/manifests/" manifest;
      "~^/v2/.+/blobs/" blob;
    }
    map $status $cf_class {
      default 5xx;
      "~^1" 1xx;
      "~^2" 2xx;
      "~^3" 3xx;
      "~^4" 4xx;
    }
    log_format cf_metrics '$host|$cf_result|$cf_kind|$cf_class|$request_method|$body_bytes_sent|$status|$request_time';
  '';

  common =
    {
      resolver,
      zones,
      tmp ? "/tmp",
      metricsLog ? null,
    }:
    ''
      resolver ${resolver} valid=300s ipv6=off;
      resolver_timeout 5s;
      server_tokens off;
      # the image's compiled-in temp paths are on its read-only root: all of them under one writable directory
      client_body_temp_path ${tmp}/client;
      proxy_temp_path ${tmp}/proxy;
      fastcgi_temp_path ${tmp}/fastcgi;
      uwsgi_temp_path ${tmp}/uwsgi;
      scgi_temp_path ${tmp}/scgi;
      default_type application/octet-stream;
      ${directMaps}
      ${
        if metricsLog == null then
          "access_log off;"
        else
          "${metricsMaps}access_log syslog:server=${metricsLog},tag=cachefront,nohostname cf_metrics;"
      }
      sendfile on;
      tcp_nopush on;
      proxy_buffer_size 32k;
      proxy_buffers 8 32k;
      proxy_busy_buffers_size 64k;
      keepalive_timeout 65;
      gzip on;
      gzip_proxied any;
      # a compressed answer says it varies by Accept-Encoding, so a cache downstream (`idx`) keeps one entry per variant
      gzip_vary on;
      gzip_types application/json application/vnd.npm.install-v1+json application/vnd.pypi.simple.v1+json application/vnd.pypi.simple.v1+html text/plain;
      # Per-IP rate and connection limits.
      limit_req_zone $binary_remote_addr zone=perip:10m rate=300r/s;
      limit_conn_zone $binary_remote_addr zone=perconn:10m;
      ${zones}
    '';

  methodsOf =
    k:
    k.methods or [
      "GET"
      "HEAD"
    ];
  methodIf =
    k: "if ($request_method !~ ^(${lib.concatStringsSep "|" (methodsOf k)})$) { return 405; }";
  # A kind with writePaths (nix: Celler's /_api/) opens every method on those paths only; the method check then moves into `location /`.
  # `limits`: the per-IP limit, on the public fronts only (the dev-proxy sees nothing but the fronts, and srv's is reachable from the local LAN only: a cargo build opens hundreds of index requests at once).
  guardFor = k: guardWith true k;
  guardWith = limits: k: ''
    ${lib.optionalString (!(k ? writePaths)) (methodIf k)}
    ${lib.optionalString limits "limit_req zone=perip burst=1000 nodelay;\n    limit_conn perconn 200;"}
    ${lib.optionalString (
      k ? maxBody
    ) "client_max_body_size ${k.maxBody};\n    proxy_request_buffering off;"}
  '';
  guard = guardFor { };

  tlsServer =
    {
      listen,
      name,
      cert,
      key,
      pp ? false,
    }:
    ''
      ${lib.concatMapStringsSep "\n    " (
        l: "listen ${l} ssl${lib.optionalString pp " proxy_protocol"};"
      ) listen}
      ${lib.optionalString pp "set_real_ip_from 127.0.0.1;\n    real_ip_header proxy_protocol;"}
      http2 on;
      server_name ${name};
      ssl_certificate ${cert};
      ssl_certificate_key ${key};
      ssl_protocols TLSv1.2 TLSv1.3;
    '';

  # Rendered per role. `tree` is the dev-proxy file tree root.
  mkProxyServers =
    {
      tree,
      mode,
      listen,
      cert,
      key,
      name ? (k: host k),
      rustPin ? null,
      nightlyPin ? null,
    }:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList
        (kind: text: ''
          server {
            ${tlsServer {
              inherit listen cert key;
              name = name kind;
            }}
            ${guardWith false { }}
            ${lib.optionalString (mode == "origin") ''
              # The listing of the stored tree for downstream copy-only fill: JSON, one directory per request, public data only.
              location ^~ /_tree/ {
                alias ${tree}/${kind}/;
                autoindex on;
                autoindex_format json;
              }
            ''}
            ${text}
            ${lib.optionalString (mode == "relay" && devKinds ? ${kind}) (directFor kind)}
          }
        '')
        (
          lib.filterAttrs (k: _: devKinds ? ${k}) (routes {
            inherit
              tree
              mode
              rustPin
              nightlyPin
              ;
          })
        )
    );

in
rec {
  inherit
    cat
    domain
    host
    devKinds
    followGateway
    ;

  # The configuration (HCL) of the prometheus-nginxlog-exporter that counts the `metricsLog` lines: syslog on `syslog` (the address the nginx of the same host or pod
  # sends to), /metrics on `listen` (host:port). Series: cachefront_http_response_count_total, cachefront_http_response_size_bytes and the histogram
  # cachefront_http_response_time_seconds_hist by vhost, result, kind, status, code (the exact status)
  # (the class: the line carries $cf_class where the exporter's format names $status) and method. The cardinality is bounded by the maps above.
  exporterConfig =
    {
      listen,
      syslog ? "127.0.0.1:5531",
    }:
    let
      hp = lib.splitString ":" listen;
    in
    ''
      listen {
        address = "${lib.head hp}"
        port = ${lib.last hp}
        metrics_endpoint = "/metrics"
      }
      namespace "cachefront" {
        format = "$host|$upstream_cache_status|$kind|$status|$request|$body_bytes_sent|$code|$request_time"
        # the duration of every answer as a histogram (cachefront_http_response_time_seconds_hist);
        # few buckets keep the series count small (labels as below)
        histogram_buckets = [0.05, 0.25, 1, 5, 30, 120]
        source {
          syslog {
            listen_address = "udp://${syslog}"
            format = "rfc3164"
            tags = ["cachefront"]
          }
        }
        relabel "vhost" {
          from = "host"
          match "^([a-z0-9-]+)\\.${lib.replaceStrings [ "." ] [ "\\\\." ] domain}$" {
            replacement = "$1"
          }
          match ".*" {
            replacement = "other"
          }
        }
        relabel "result" {
          from = "upstream_cache_status"
        }
        relabel "kind" {
          from = "kind"
        }
        # the exact status code next to its class (`status`): a 500 and a 502 tell different stories
        relabel "code" {
          from = "code"
        }
      }
    '';

  # The in-cluster S3 gateway that Celler's 307 points at. The redirect target used to be resolved per request
  # (a variable in proxy_pass), so a cluster-DNS lookup that timed out during a rollout failed the request (502) although the Service address
  # had not changed. As an upstream with `resolve` nginx (1.27.3+) keeps the previous addresses when a lookup fails. The map takes the path
  # and query of the Location (the presigned signature) and is empty for any other host, which answers 502.
  followUpstream =
    if followGateway == null then
      ""
    else
      ''
        upstream follow_gw {
          zone follow_gw 64k;
          server ${followGateway} resolve;
        }
        map $upstream_http_location $follow_gw_uri {
          default "";
          "~^https://${lib.replaceStrings [ "." ] [ "\\." ] followGateway}(?<p>/.*)$" $p;
        }
      '';

  # dev-proxy on node a (origin = the real registries). Listens on one TLS port (the cluster certificate); the front
  # sends the kind's cache name as Host, so the server_name picks the kind.
  backend =
    {
      tree ? "/data/tree",
      cacheDir ? "/data/idx",
      listen ? [ "5443" ],
      cert ? "/tls/tls.crt",
      key ? "/tls/tls.key",
      resolver,
      pid ? "/tmp/nginx.pid",
      metricsLog ? null,
    }:
    ''
      worker_processes auto;
      pid ${pid};
      events { worker_connections 4096; }
      http {
        ${common {
          inherit resolver metricsLog;
          zones = "proxy_cache_path ${cacheDir} levels=1:2 keys_zone=idx:20m max_size=2g inactive=1d use_temp_path=off;";
        }}
        ${mkProxyServers {
          inherit
            tree
            cert
            key
            listen
            ;
          mode = "origin";
        }}
      }
    '';

  # The public hot tier of node a or b. `backends` maps a kind to its backend address (host:port, TLS); a kind without
  # an entry answers 503 until its backend exists. `role` is "a" or "b".
  front =
    {
      role,
      backends,
      cacheDir ? "/cache",
      maxSize ? "260g",
      minFree ? "42g",
      pp ? true,
      listen ? (
        if pp then
          [ "127.0.0.1:9443" ]
        else
          [
            "443"
            "[::]:443"
          ]
      ),
      cert ? "/tls/tls.crt",
      key ? "/tls/tls.key",
      resolver,
      caBundle ? "/etc/ssl/cluster-ca.pem",
      channelDir ? "/channel",
      pid ? "/tmp/nginx.pid",
      metricsLog ? null,
    }:
    assert (lib.any (k: k.followRedirect or false) (lib.attrValues kinds)) -> (followGateway != null);
    let
      # Optional fleet Rust release pin: pulled into `channelDir` and served here in place of upstream's
      # mutable manifest, so a job keeps the release the producer has warmed until the producer publishes the next one.
      rustPin = if rust == null then null else rust.frontPinDir channelDir;
      nightlyPin = if rust == null then null else rust.frontNightlyPinDir channelDir;
      # The pulled copy of the signed rollout pointer is served under the site's
      # delivery name (catalog `delivery.front`), not under a cache name.
      channelLocations = ''
        location = ${cat.channel.path} {
          alias ${channelDir}/stable.json;
          default_type application/json;
          add_header Cache-Control "no-cache" always;
        }
        location ^~ ${cat.channel.prefix} { return 404; }
      '';
      # The delivery name of this site: the pointer and nothing else (GET/HEAD, no cache, every other path 404).
      deliveryServer = ''
        server {
          ${tlsServer {
            inherit
              listen
              cert
              key
              pp
              ;
            name = cat.delivery.front;
          }}
          ${guardWith true { }}
          ${channelLocations}
          location / { return 404; }
        }
      '';
      one =
        kind: k:
        let
          b0 = backends.${kind} or null;
          be =
            if b0 == null then
              null
            else if builtins.isAttrs b0 then
              b0.addr
            else
              b0;
          beName = if builtins.isAttrs b0 then b0.name else lib.head (lib.splitString ":" be);
          hot = k.hot.${role} or false;
          # The fleet's Rust release pin on this node: served from the channel volume (no cache, no backend), so a job
          # that starts before the producer publishes keeps the release whose compile-cache entries are still valid.
          pinExact = file: name: ''
            location = /dist/${file} {
              alias ${rustPin}/${file};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
              error_page 404 = @${name};
            }
          '';
          # The nightly pin of the same producer: the dated manifest pair under the rolling name and the pin file that
          # names the dated toolchain. The pin file has no upstream fallback (a consumer without it does nothing).
          nightlyExact = file: url: name: ''
            location = /dist/${url} {
              alias ${nightlyPin}/${file};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
              error_page 404 = @${name};
            }
          '';
          nightlyPinExact = ''
            location = /dist/channel-rust-nightly-pin {
              alias ${nightlyPin}/${rust.nightlyPinFile};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
          '';
          # The fallback: the same request as `location /` below, to the dev-proxy backend (upstream's mutable manifest),
          # for a fleet whose producer has not published a pin yet.
          pinFallback = name: ''
            location @${name} {
              proxy_pass https://${be};
              proxy_http_version 1.1;
              proxy_set_header Host $host;
              proxy_ssl_server_name on;
              proxy_ssl_name ${beName};
              proxy_ssl_verify on;
              proxy_ssl_trusted_certificate ${caBundle};
            }
          '';
          # Only the rust kind, and only when a pin directory is configured (a backend/origin has none).
          pinLocations = lib.optionalString (kind == "rust" && rust != null && rustPin != null) (
            lib.concatMapStringsSep "\n" (
              f: pinExact f "pin_${lib.replaceStrings [ "." ] [ "_" ] f}"
            ) rust.pinFiles
          );
          pinFallbacks = lib.optionalString (kind == "rust" && rust != null && rustPin != null) (
            lib.concatMapStringsSep "\n" (
              f: pinFallback "pin_${lib.replaceStrings [ "." ] [ "_" ] f}"
            ) rust.pinFiles
          );
          nightlyLocations = lib.optionalString (kind == "rust" && rust != null && nightlyPin != null) (
            nightlyPinExact
            +
              lib.concatMapStringsSep "\n" (f: nightlyExact f f "nightly_${lib.replaceStrings [ "." ] [ "_" ] f}")
                [
                  rust.nightlyManifest
                  "${rust.nightlyManifest}.sha256"
                ]
          );
          nightlyFallbacks = lib.optionalString (kind == "rust" && rust != null && nightlyPin != null) (
            lib.concatMapStringsSep "\n" (f: pinFallback "nightly_${lib.replaceStrings [ "." ] [ "_" ] f}") [
              rust.nightlyManifest
              "${rust.nightlyManifest}.sha256"
            ]
          );
        in
        ''
          server {
            ${tlsServer {
              inherit
                listen
                cert
                key
                pp
                ;
              name = host kind;
            }}
            ${guardFor k}
            ${pinLocations}
            ${nightlyLocations}
            ${
              if be == null then
                "location / { return 503 'backend not ready\\n'; }"
              else
                ''
                  ${pinFallbacks}${nightlyFallbacks}${
                    lib.concatMapStringsSep "\n" (wp: ''
                      # ${wp}: writes and API calls, every method, never cached, no body limit, streamed (writes are protected by the backend's own tokens)
                      location ^~ ${wp} {
                        proxy_pass https://${be};
                        proxy_http_version 1.1;
                        proxy_set_header Host $host;
                        proxy_request_buffering off;
                        proxy_buffering off;
                        client_max_body_size 0;
                        proxy_read_timeout 3600s;
                        proxy_send_timeout 3600s;
                        proxy_ssl_server_name on;
                        proxy_ssl_name ${beName};
                        proxy_ssl_verify on;
                        proxy_ssl_trusted_certificate ${caBundle};
                      }
                    '') (k.writePaths or [ ])
                  }
                  location / {
                    ${lib.optionalString (k ? writePaths) (methodIf k)}
                    proxy_pass https://${be};
                    proxy_http_version 1.1;
                    proxy_set_header Host $host;
                    ${lib.optionalString (k.unbuffered or false)
                      "proxy_buffering off;\n                proxy_read_timeout 3600s;\n                proxy_send_timeout 3600s;"
                    }
                    proxy_ssl_server_name on;
                    proxy_ssl_name ${beName};
                    proxy_ssl_verify on;
                    proxy_ssl_trusted_certificate ${caBundle};
                    ${lib.optionalString (devKinds ? ${kind}) ''
                      # Resilience: the dev-proxy or the upstream registry answered 5xx; retry the same request
                      # straight at the real upstream instead of failing the build. Cached entries were already tried stale above.
                      proxy_intercept_errors on;
                      error_page 500 502 503 504 = @direct_${kind};
                    ''}
                    ${lib.optionalString (k.followRedirect or false) ''
                      # Celler answers a single-chunk NAR with a 307 to a presigned URL of its in-cluster S3 gateway (not reachable from outside, hard-coded
                      # in cellerd). The front follows it itself, so a client only ever sees 200 with bytes.
                      proxy_intercept_errors on;
                      error_page 307 = @follow_${kind};
                    ''}
                    ${lib.optionalString hot ''
                      # pass a client Range through: the 206 is the cacheable object for crs (see the ranged route)
                      proxy_set_header Range $http_range;
                      # The cache key below carries no Accept-Encoding and Vary is ignored, so the stored body must not depend on it. A client that sent
                      # `Accept-Encoding: gzip` used to reach the backend through here; the backend's gzip filter answered a text kind (go .mod/.info,
                      # crates index, pypi simple) with a gzip body + `Content-Encoding: gzip`, this cache kept it for the next five minutes, and then
                      # every client WITHOUT that header got the gzip bytes: downstream proxy_store wrote them as the `.mod`/`.info` file.
                      # The backend therefore always answers identity; the `gzip on` of `common` compresses per client on the way out.
                      proxy_set_header Accept-Encoding "";
                      proxy_cache hot;
                      # HEAD stays HEAD towards the backend (a SigV4 signature covers the method) and has its own entries; a signed request is neither served from
                      # nor stored in the cache
                      proxy_cache_convert_head off;
                      proxy_cache_bypass $http_authorization;
                      proxy_no_cache $http_authorization;
                      # $http_range is in the key: a Range response (crs) must never be served to a request for the whole
                      # object, and an immutable artifact asked for a range must not collide with the plain entry.
                      proxy_cache_key "$request_method|$host$uri$is_args$args|$http_accept|$http_range";
                      proxy_cache_valid 200 206 ${k.cacheTtl or "5m"};
                      proxy_cache_lock on;
                      # the CDN's 206 carries Vary: Authorization; without ignoring Vary nginx refuses to store it
                      proxy_ignore_headers Vary;
                      proxy_cache_use_stale error timeout updating http_502 http_503 http_504;
                    ''}
                  }
                  ${lib.optionalString (k.followRedirect or false) ''
                    location @follow_${kind} {
                      # the Location is a full https URL on the in-cluster S3 gateway (followGateway): the front dials the named upstream below (its
                      # addresses are kept when a lookup fails during a rollout) and sends the Host (name:port) the presigned signature covers
                      if ($follow_gw_uri = "") { return 502; }
                      proxy_pass https://follow_gw$follow_gw_uri;
                      proxy_http_version 1.1;
                      proxy_set_header Host ${followGateway};
                      proxy_set_header Authorization "";
                      proxy_ssl_server_name on;
                      proxy_ssl_name ${lib.head (lib.splitString ":" followGateway)};
                      proxy_ssl_verify on;
                      proxy_ssl_trusted_certificate ${caBundle};
                      ${lib.optionalString hot ''
                        # pass a client Range through: the 206 is the cacheable object for crs (see the ranged route)
                        proxy_set_header Range $http_range;
                        proxy_cache hot;
                        proxy_cache_convert_head off;
                        proxy_cache_bypass $http_authorization;
                        proxy_no_cache $http_authorization;
                        # another key than `location /`, whose cache lock on the original key is still held while this runs (the same key would wait out the lock timeout)
                        proxy_cache_key "follow|$request_method|$host$uri$is_args$args|$http_accept";
                        proxy_cache_valid 200 206 7d;
                        proxy_cache_lock on;
                        proxy_cache_use_stale error timeout updating http_502 http_503 http_504;
                      ''}
                    }
                  ''}
                  ${lib.optionalString (devKinds ? ${kind}) (directFor kind)}
                ''
            }
          }
        '';
    in
    ''
      worker_processes auto;
      pid ${pid};
      events { worker_connections 8192; }
      http {
        ${common {
          inherit resolver metricsLog;
          zones = "proxy_cache_path ${cacheDir} levels=1:2 keys_zone=hot:100m max_size=${maxSize} min_free=${minFree} inactive=60d use_temp_path=off;";
        }}
        # the probe of the pod: plain HTTP on the loopback only (the TLS listeners speak the PROXY protocol, a bare connect to them logs an error)
        server {
          listen 127.0.0.1:9444;
          access_log off;
          location = /healthz { return 200 "ok\n"; }
        }
        ${lib.optionalString (lib.any (k: k.followRedirect or false) (
          lib.attrValues kinds
        )) followUpstream}
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList one kinds)}
        ${deliveryServer}
      }
    '';

  # The local replica (`srv`): tree on disk, index cache, origin = upstream fronts (round robin).
  # Other kinds (nix, sccache, oci) are served by their own local backends via `local`.
  srv =
    {
      tree,
      cacheDir,
      fra ? map (ip: "${ip}:443") (lib.attrValues cat.nodes),
      local ? { },
      listen ? [
        "443"
        "[::]:443"
      ],
      fleetListen ? null,
      cert,
      key,
      resolver,
      pid ? "/run/nginx/nginx.pid",
      metricsLog ? null,
    }:
    ''
      worker_processes auto;
      pid ${pid};
      events { worker_connections 4096; }
      http {
        ${common {
          inherit resolver metricsLog;
          zones = "proxy_cache_path ${cacheDir} levels=1:2 keys_zone=idx:20m max_size=2g inactive=1d use_temp_path=off;";
        }}
        upstream fra {
          ${lib.concatMapStringsSep "\n        " (ip: "server ${ip};") fra}
        }
        # The producer's own pin: what the local replica reads, and the single writer.
        ${mkProxyServers {
          inherit
            tree
            cert
            key
            listen
            ;
          mode = "relay";
          rustPin = if rust == null then null else rust.srvPinDir;
          nightlyPin = if rust == null then null else rust.srvNightlyPinDir;
        }}
        # The pin's overlay listener: its own port, its own server, serving only the manifest pair and nightly pin files.
        ${lib.optionalString (fleetListen != null && rust != null) ''
          server {
            ${tlsServer {
              listen = fleetListen;
              inherit cert key;
              name = host "rust";
            }}
            location = /dist/${rust.manifest} {
              alias ${rust.srvPinDir}/${rust.manifest};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
            location = /dist/${rust.manifest}.sha256 {
              alias ${rust.srvPinDir}/${rust.manifest}.sha256;
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
            # The nightly pin of the same producer: the dated manifest pair under the rolling name and the pin file.
            location = /dist/${rust.nightlyManifest} {
              alias ${rust.srvNightlyPinDir}/${rust.nightlyManifest};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
            location = /dist/${rust.nightlyManifest}.sha256 {
              alias ${rust.srvNightlyPinDir}/${rust.nightlyManifest}.sha256;
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
            location = /dist/channel-rust-nightly-pin {
              alias ${rust.srvNightlyPinDir}/${rust.nightlyPinFile};
              default_type text/plain;
              add_header Cache-Control "no-cache" always;
            }
            location / { return 404; }
          }
        ''}
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (kind: addr: ''
            server {
              ${tlsServer {
                inherit listen cert key;
                name = host kind;
              }}
              ${guardWith false (cat.kinds.${kind} or { })}
              location / {
                proxy_pass ${addr};
                proxy_set_header Host $host;
                proxy_http_version 1.1;
              }
            }
          '') local
        )}
      }
    '';
}
