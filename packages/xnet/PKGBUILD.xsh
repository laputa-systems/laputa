##! The xnet encrypted mesh node: the pinned xnet sources, the XSH runtime those
##! sources require, the xnet-adapter binary from the checksum-pinned release and
##! the `xnet` xinit service. Laputa builds none of them; the pins are the source.

use pm.util as pm_util

## Package name.
export const name = "xnet"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## xnet has no numbered releases; the version names the pinned commit below.
export const ver = "0.1.0"

## Package release revision.
export const rel = "2"

## The payload is static: the runtime, the adapter and the XSH sources link no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## The build installs an xinit service module; xinit runs it at runtime.
export const runtime_only_deps = ["xinit"]

## Preserve the released binaries without stripping.
export const nostrip = true

# The pinned xnet commit. The native adapter still comes from the d910aac release.
const xnet_commit = "285fb1c2bad32ed5e2865602b4e418a07b31b5fa"
const xnet_release = "release-d910aac"

# The XSH release xnet's crypto primitives need; the image's own xsh pin predates them.
const xsh_release = "release-34d13701b43f9850420efc98e68b0f87bec74565"

## Where the package puts the runtime, the sources and the adapter.
export const runtime_path = p"usr/lib/xnet/bin/xsh"
## The adapter binary, one per peer at run time.
export const adapter_path = p"usr/lib/xnet/bin/xnet-adapter"
## The xnet XSH sources, the module path the daemon runs with.
export const sources_path = p"usr/lib/xnet/src"
## The xinit service module installed for `xnet`.
export const service_path = p"usr/lib/xinit/services/xnet.xsh"

## The xnet source archive, the XSH runtime it runs on, the adapter binary and the
## service module.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/xnet/archive/{xnet_commit}.tar.gz => xnet",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "fcfc6615e46f3b8c58d97d0ed5d3d15cca727512c8a0b837ca4d0168e9555398",
      },
    ],
  },
  {
    source: fp"https://github.com/laputa-systems/xsh/releases/download/{xsh_release}/xsh-{xsh_release}-ARCH-linux-musl => xsh",
    kind: "file",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "aarch64",
        sha256: "38eb927f635c53912f57f49a7f581aa45a57a5b55f1345fd961ea6a69f800aeb",
      },
      {
        arch: "x86_64",
        sha256: "97807843b025a8194718a85f7beb5da2a6678261fa739e20995b1ab5bb6d4ad8",
      },
    ],
  },
  {
    source: fp"https://github.com/laputa-systems/xnet/releases/download/{xnet_release}/xnet-adapter-ARCH-linux-musl => adapter",
    kind: "file",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "aarch64",
        sha256: "8635eafcf3afd769689227466b30e18d65417e75334bc3f189e6fa22a06755b0",
      },
      {
        arch: "x86_64",
        sha256: "edcf9abf5e46766ea87b0f08a6e282ab190f6c55f8a3e6166537f49fc76fd1a4",
      },
    ],
  },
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
]

## Installed package file tree. The service module, runtime and sources are files;
## /etc/xnet receives the operator's config and /var/lib/xnet the durable state.
export const filetree = [
  {
    path: adapter_path,
    kind: "binary",
  },
  {
    path: runtime_path,
    kind: "binary",
  },
  {
    path: service_path,
    kind: "file",
  },
  {
    path: sources_path,
    kind: "tree",
  },
]

## Install the pinned runtime, adapter, xnet sources and service module under `dest`.
## A missing member fails the build, so a partial payload never becomes a package.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  fs.install(fp"xsh/xsh-{xsh_release}-{arch}-linux-musl", fp"{dest}/{runtime_path}", 0o755, parents: true, overwrite: true)
  fs.install(fp"adapter/xnet-adapter-{arch}-linux-musl", fp"{dest}/{adapter_path}", 0o755, parents: true, overwrite: true)
  guard p"xnet/src".is_dir() else {
    fail "xnet source archive is missing src"
  }
  let _ = fs.copy_tree(p"xnet/src", fp"{dest}/{sources_path}", parents: true, overwrite: true)?
  fs.install(p"service.xsh", fp"{dest}/{service_path}", 0o644, parents: true, overwrite: true)
  fp"{dest}/etc/xnet".mkdir(parents: true)
  fp"{dest}/var/lib/xnet".mkdir(parents: true)
  fp"{dest}/var/lib/xnet".chmod(0o700)
}
