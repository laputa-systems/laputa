##! Package recipe for crabtables, the pure-Rust nftables stack (`nfcrt`) and the firewall service.
use pm.rust as pm_rust

## Package recipe export.
export const name = "crabtables"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
## The `nfcrt` crate version of the pinned laputa-systems/crabtables commit.
export const ver = "0.1.0"

## Package recipe export.
export const rel = "4"

## Package recipe export.
## `nfcrt` links libc only: it speaks nfnetlink itself.
export const deps = ["crabc-runtime"]

## Package recipe export.
export const mkdeps_target = ["crabc-dev"]

## Buildlib's Crabc linker uses unstable Cargo settings, so the build takes the nightly toolchain.
export const mkdeps_host = ["buildlib", "llvm-toolchain", "rust-nightly"]

## The build installs an xinit service module; xinit runs it at runtime.
export const runtime_only_deps = ["xinit"]

## Package recipe export.
## The independent upstream commit and its locked crate set. Fixes land in
## laputa-systems/crabtables first; this pin and the Cargo.lock checksum move
## together.
export const upstream_sources = [
  {
    source: p"https://github.com/laputa-systems/crabtables/archive/38646b8f2f6ee7256c448849edda4459842a2e10.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "8d4cf5609e0833b6aca1f0aeb963ae9022fca2714a3fcaefd237102a6e6a1a12",
      },
    ],
  },
  {
    source: p"https://raw.githubusercontent.com/laputa-systems/crabtables/38646b8f2f6ee7256c448849edda4459842a2e10/Cargo.lock => vendor",
    kind: "cargo-vendor",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "8fa6a7880cdc6cc02fc5e2317dbb5e165dbf0ca15c283d09bff591b8396dbdac",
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
  {
    source: p"nftables.conf",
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

## Package recipe export.
## `nfcrt` is called by name; no `nft` compatibility link is installed, because
## nothing in the image or the guest drills invokes `nft`.
export const filetree = [
  {
    path: p"usr/bin/nfcrt",
    kind: "binary",
  },
  {
    path: p"usr/lib/xinit/services/firewall.xsh",
    kind: "file",
  },
  {
    path: p"etc/nftables.conf",
    kind: "file",
  },
]

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let release = pm_rust.build_sharing_crabc(["nfcrt"], ["--package", "nfcrt", "--bin", "nfcrt"])?

  fs.install(release / "nfcrt", fp"{dest}/usr/bin/nfcrt", 0o755, parents: true, overwrite: true)
  fs.install(p"service.xsh", fp"{dest}/usr/lib/xinit/services/firewall.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"nftables.conf", fp"{dest}/etc/nftables.conf", 0o644, parents: true, overwrite: true)
}
