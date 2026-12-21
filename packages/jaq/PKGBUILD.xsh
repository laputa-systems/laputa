##! jaq, installed from the checksum-pinned release archive of the laputa-systems/jaq fork.
##! Laputa builds no jaq; the archive is the only source.

use pm.util as pm_util

## Package name.
export const name = "jaq"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The jaq version the release archive reports.
export const ver = "3.2.0"

## Package release revision.
export const rel = "1"

## The archive executable is static-pie; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping.
export const nostrip = true

const release_tag = "release-477b0407d558e61531336f9ac5040d200cf5d728"

## The release archive holds one executable, `jaq-<triple>`.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/jaq/releases/download/{release_tag}/jaq-ARCH-unknown-linux-musl.tar.xz => jaq",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "aarch64",
        sha256: "27e723b7c95775511070d9e9c88206ed1b3fbec8ef1bc35d7b083d357b1a28ed",
      },
      {
        arch: "x86_64",
        sha256: "47ab25725dd0dc99643bd3151b88fed7105a1ff45da247619f6debde17bd6765",
      },
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/jaq", kind: "binary"},
]

## Install the unpacked release executable as `usr/bin/jaq`.
export proc install_release(release: Path, arch: Str, dest: Path) [fs, error] {
  let source = fp"{release}/jaq-{arch}-unknown-linux-musl"

  guard source.exists() else {
    fail f"jaq release archive is missing jaq-{arch}-unknown-linux-musl"
  }

  fs.install(source, fp"{dest}/usr/bin/jaq", 0o755, parents: true, overwrite: true)
}

## Build and install the jaq package from the staged release archive.
export proc build(dest: Path) [fs, env, error] {
  install_release(p"jaq", pm_util.target_arch()?, dest)
}
