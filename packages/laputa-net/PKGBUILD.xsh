##! XSH module `PKGBUILD` package and build operations.
## Package recipe export.
export const name = "laputa-net"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1"

## Exported declaration `rel`.
export const rel = "14"

## Exported declaration `deps`.
export let deps = []

## Exported declaration `mkdeps_host`.
export let mkdeps_host = []

## The build installs the service modules, interface config, the IPv6
## policy drop-in rc.boot loads from /usr/lib/sysctl.d, and the IPv6 resolver
## listener. At runtime xinit runs the services: net drives the xsh core
## applets ifup/ifdown for loopback, dhcp-eth0 supervises dhcpc for the virtual
## Ethernet lease, and ra-eth0 supervises the XSH listener that carries
## router-advertised resolvers into dhcpc's resolver coordinator. A wireless
## profile must add wpa_supplicant and a service of its own.
export const runtime_only_deps = ["xinit", "xsh"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"service.xsh",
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
    source: p"dhcp-eth0.xsh",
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
    source: p"interfaces",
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
    path: p"etc/network/if-down.d",
    kind: "tree",
  },
  {
    path: p"etc/network/if-post-down.d",
    kind: "tree",
  },
  {
    path: p"etc/network/if-pre-down.d",
    kind: "tree",
  },
  {
    path: p"etc/network/if-pre-up.d",
    kind: "tree",
  },
  {
    path: p"etc/network/if-up.d",
    kind: "tree",
  },
  {
    path: p"etc/network/interfaces",
    kind: "file",
  },
  {
    path: p"usr/lib/sysctl.d/20-ipv6.conf",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/net.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/dhcp-eth0.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/ra-eth0.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/laputa-net/ra_resolver.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/laputa-net/ra-resolver.xsh",
    kind: "file",
  },
]

## Exported declaration `build`.
export proc build(dest: Path) [fs, error] {
  fs.install(p"service.xsh", fp"{dest}/usr/lib/xinit/services/net.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"dhcp-eth0.xsh", fp"{dest}/usr/lib/xinit/services/dhcp-eth0.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"interfaces", fp"{dest}/etc/network/interfaces", 0o644, parents: true, overwrite: true)
  fs.install(p"ipv6.conf", fp"{dest}/usr/lib/sysctl.d/20-ipv6.conf", 0o644, parents: true, overwrite: true)
  fs.install(p"ra-eth0.xsh", fp"{dest}/usr/lib/xinit/services/ra-eth0.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"ra_resolver.xsh", fp"{dest}/usr/lib/laputa-net/ra_resolver.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"ra-resolver.xsh", fp"{dest}/usr/lib/laputa-net/ra-resolver.xsh", 0o755, parents: true, overwrite: true)
  fp"{dest}/etc/network/if-pre-up.d".mkdir()
  fp"{dest}/etc/network/if-up.d".mkdir()
  fp"{dest}/etc/network/if-down.d".mkdir()
  fp"{dest}/etc/network/if-pre-down.d".mkdir()
  fp"{dest}/etc/network/if-post-down.d".mkdir()
}
