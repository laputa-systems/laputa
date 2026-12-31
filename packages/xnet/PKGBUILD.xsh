##! The xnet mesh node sources, adapter and xinit service for the system XSH.

use pm.util as pm_util

## Package name.
export const name = "xnet"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## xnet has no numbered releases; the version names the pinned commit below.
export const ver = "0.1.0"

## Package release revision.
export const rel = "2"

## The payload is static: the adapter and the XSH sources link no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## The build installs an xinit service module; xinit runs it at runtime.
export const runtime_only_deps = ["xinit", "xsh", "crabtables", "laputa-net"]

## Preserve the released binaries without stripping.
export const nostrip = true

# The pinned xnet commit. The native adapter still comes from the d910aac release.
const xnet_commit = "285fb1c2bad32ed5e2865602b4e418a07b31b5fa"
const xnet_release = "release-d910aac"

## The installed check uses xnet's own parser before enrollment.
export const check_path = p"usr/lib/xnet/configured.xsh"
## The adapter binary, one per peer at run time.
export const adapter_path = p"usr/lib/xnet/bin/xnet-adapter"
## The xnet XSH sources, the module path the daemon runs with.
export const sources_path = p"usr/lib/xnet/src"
## The xinit service module installed for `xnet`.
export const service_path = p"usr/lib/xinit/services/xnet.xsh"

## The xnet source archive, adapter binary, service module and license files.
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
  {source: p"LICENSE", kind: "file", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]},
  {source: p"THIRD-PARTY.txt", kind: "file", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]},
]

## Installed package file tree. The service module, configuration check and sources are files;
## /etc/xnet receives the operator's config and /var/lib/xnet the durable state.
export const filetree = [
  {path: p"usr/share/licenses/xnet/LICENSE", kind: "file"},
  {path: p"usr/share/licenses/xnet/THIRD-PARTY.txt", kind: "file"},
  {
    path: adapter_path,
    kind: "binary",
  },
  {
    path: check_path,
    kind: "file",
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

## Install the pinned adapter, xnet sources and service module under `dest`.
## A missing member fails the build, so a partial payload never becomes a package.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  fs.install(fp"adapter/xnet-adapter-{arch}-linux-musl", fp"{dest}/{adapter_path}", 0o755, parents: true, overwrite: true)
  guard p"xnet/src".is_dir() else {
    fail "xnet source archive is missing src"
  }
  let _ = fs.copy_tree(p"xnet/src", fp"{dest}/{sources_path}", parents: true, overwrite: true)?
  fp"{dest}/{check_path}".write("""##! Validate before enrollment, when identity keys may still be empty.
use node.agentlib as agentlib

proc main(agent: Str) {
  let config = match agentlib.load_agent_config(agent, false) {
    Ok(value) => value
    Err(_) => { exit 1 }
  }
  guard config.interface == "wg0" and config.underlay_bind_base == 52840 else {
    exit 1
  }
}
""", mode: 0o644)
  fs.install(p"service.xsh", fp"{dest}/{service_path}", 0o644, parents: true, overwrite: true)
  for file in ["LICENSE", "THIRD-PARTY.txt"] {
    fs.install(fp"{file}", fp"{dest}/usr/share/licenses/xnet/{file}", 0o644, parents: true, overwrite: true)
  }
  fp"{dest}/etc/xnet".mkdir()
  fp"{dest}/var/lib/xnet".mkdir()
  fp"{dest}/var/lib/xnet".chmod(0o700)
}
