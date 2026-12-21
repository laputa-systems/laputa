##! XSH module `PKGBUILD` package and build operations.
## Package recipe export.
export const name = "laputa-net-ipv6"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1"

## Exported declaration `rel`.
export const rel = "1"

## Exported declaration `deps`.
export let deps = []

## Exported declaration `mkdeps_host`.
export let mkdeps_host = []

## The build installs the IPv6 policy drop-in, ordered after laputa-net's
## IPv6-off drop-in so rc.boot applies it last, and the router-advertisement
## resolver listener with its xinit service `ra-eth0`. The listener
## contributes to the resolver coordinator that laputa-net's dhcp-eth0
## configures, and the policy admits IPv6 traffic only behind crabtables'
## ruleset, so both are required at runtime.
export const runtime_only_deps = ["xinit", "xsh", "laputa-net", "crabtables"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"ipv6.conf",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"ra-eth0.xsh",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"ra_resolver.xsh",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"ra-resolver.xsh",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
]

## Exported declaration `filetree`.
export const filetree = [
  {
    path: p"usr/lib/sysctl.d/30-ipv6-autoconf.conf",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/ra-eth0.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/laputa-net-ipv6/ra_resolver.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/laputa-net-ipv6/ra-resolver.xsh",
    kind: "file",
  },
]

## Exported declaration `build`.
export proc build(dest: Path) [fs, error] {
  fs.install(p"ipv6.conf", fp"{dest}/usr/lib/sysctl.d/30-ipv6-autoconf.conf", 0o644, parents: true, overwrite: true)
  fs.install(p"ra-eth0.xsh", fp"{dest}/usr/lib/xinit/services/ra-eth0.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"ra_resolver.xsh", fp"{dest}/usr/lib/laputa-net-ipv6/ra_resolver.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"ra-resolver.xsh", fp"{dest}/usr/lib/laputa-net-ipv6/ra-resolver.xsh", 0o755, parents: true, overwrite: true)
}
