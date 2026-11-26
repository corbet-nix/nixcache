# nixcache — deploy ccch, the cache edge

[ccch](https://git.corbet.ch/corbet-infra/ccch) puts every build cache — compiler caches (kache,
sccache), Nix binary caches, published bundles — into **one S3 bucket** and runs an **edge** at each
site: an S3 endpoint that keeps the hot part on local disk, acknowledges writes once they are on that
disk and uploads them in the background. One eviction **play** keeps every level inside its space:
caches grow into whatever fits and give space back, coldest first, when anything else needs it.

This repository is the deployment: a Nix package, NixOS modules and an OCI image.

```
             build hosts, CI, workstations                       outside clients
                    | S3 (loopback / LAN)                          | S3 over HTTPS
                    v                                              v
              [ edge: site A ]                              [ edge: site B ]
               hot copies, spool                             hot copies, spool
                    \                                             /
                     \______________ one S3 bucket _____________/
                                   (the store)  <- sweeper (one)
```

## Outputs

| Output | What |
|---|---|
| `packages.<system>.ccch` | The `ccch` binary (built from the locked `ccch-src` input). |
| `packages.<system>.ccch-image` | An OCI image (`ccch serve --config /etc/ccch/edge.toml`, runs as nobody). |
| `nixosModules.edge` | `services.ccch.edges.<name>`: an edge as the unit `ccch-<name>`. |
| `nixosModules.sweep` | `services.ccch.sweep`: the store sweeper on a timer. Exactly one per store. |
| `nixosModules.default` | Both. |

## An edge on NixOS

```nix
{
  inputs.nixcache.url = "git+https://git.corbet.ch/corbet-nix/nixcache.git";

  # in a NixOS configuration:
  imports = [ inputs.nixcache.nixosModules.default ];
}
```

See [examples/nixos.nix](examples/nixos.nix) for a complete edge and sweeper. The essentials:

| Setting | Meaning |
|---|---|
| `store_dir`, `spool_dir` | Hot copies, and pending uploads / read reports. Same file system as whatever the play shares space with. |
| `barrier` | Free space kept: the LOWER of `relative` and `absolute_gib`. A big volume can run nearly full; a small one keeps a share. |
| `[[bucket]]` | A bucket name the clients sign (`kache-trusted`), its key prefix in the store, its class, anonymous read. |
| `[[credential]]` | A client key pair (AWS shared-credentials file) and the buckets it may read/write. |
| `[[foreign_cache]]` | Another program's cache on the same file system that takes part in the play (e.g. JuiceFS's read cache). Its `rawstaging` directory is never touched. |
| `uploads` | `parallel`, `head_before_put` (ask the store first; saves a slow line). |

Secrets never enter the Nix store: list them in `credentials` and point the settings at
`config.services.ccch.edges.<name>.credentialPath "<id>"`.

Traffic priority of the uploads is a host decision: put it into the edge's `serviceConfig` (for
example a cgroup-based DSCP mark on the unit's store traffic).

## Classes and the play

| Class | Ages | Use |
|---|---|---|
| `publication` | newest 2 per publication pinned, older ×8 | bundles one writer publishes |
| `build-trusted` | ×1 | compile caches of trusted writers |
| `nix` | ×1 on an edge; never deleted by the sweeper (Celler's own GC does) | Nix data behind Celler |
| `build-ci` | ×2 | compile caches of everyone else |
| `pull-through` | ×4 | copies of internet content |

Effective age = time since last use × factor; the highest goes first. Last use is the latest of the
write and every hit any edge reports. Nothing used within the last day goes unless the store's
account allowance is at risk; pending uploads go last.

## The sweeper

```toml
[sweep]
allowance_tib = 3     # the account's stored-bytes allowance (all buckets)
cap_tib = 1.5         # the store bucket may grow up to this
floor_tib = 1         # ... and shrinks for other buckets down to this; the allowance wins, with an alert
barrier = { relative = 0.05, absolute_gib = 100 }
edges = ["site-a", "site-b"]   # no eviction by age while one of their read reports is late
```

The sweeper needs list, get, put and delete on the store; the edges need get and put. It writes
`ccch_store_*` and `ccch_sweep_*` metrics when `metrics_file` is set.

## Kubernetes

Use `packages.x86_64-linux.ccch-image` (load it into the node's image store or push it to a registry),
mount the configuration at `/etc/ccch/edge.toml`, key pairs as files, and `store_dir`/`spool_dir` on
the node's fast disk (hostPath or a local volume). Run the sweeper as a CronJob with
`concurrencyPolicy: Forbid` and the same image: `ccch sweep --config …`.

## Starting hot

```
ccch seed-dir --config edge.toml --bucket kache-trusted --dir /old/bucket/as/files   # e.g. a versitygw posix bucket
ccch seed-s3  --config edge.toml --bucket kache-trusted --endpoint https://old --src-bucket kache-trusted --credentials-file old.ini
```

Seeding copies newest first into the edge and queues every object for the store; the uploader asks
the store first, so an object another site already uploaded is not sent again.

## Clients

| Tool | Setting |
|---|---|
| kache | `[cache.remote] type = "s3"`, `endpoint = <edge>`, `bucket = "kache-trusted"` |
| sccache | `SCCACHE_ENDPOINT=<edge>`, `SCCACHE_BUCKET=sccache-trusted`, `SCCACHE_S3_ENABLE_VIRTUAL_HOST_STYLE=false` |
| Celler / Attic | S3 storage endpoint = the edge, bucket `nix` |

## License

MIT OR Apache-2.0 (this repository). ccch itself is LGPL-3.0-only WITH LGPL-3.0-linking-exception.
