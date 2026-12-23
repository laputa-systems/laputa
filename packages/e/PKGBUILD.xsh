##! e, the terminal editor, installed from the checksum-pinned release archive of laputa-systems/e.
##! Laputa builds no e; the archive is the only source.

use pm.util as pm_util

## Package name.
export const name = "e"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The version the release executable reports.
export const ver = "0.1.13"

## Package release revision.
export const rel = "1"

## The archive executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping.
export const nostrip = true

const release_commit = "498264d6b3bca44bd2086c413d34f13db561f746"
const licenses = ["LICENSE"]

## The release archive holds one executable, `e-ARCH-unknown-linux-musl-static`, and no license, so the license comes from the commit the release was built from.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/e/releases/download/release-{release_commit}/e-ARCH-unknown-linux-musl-static.tar.xz => e",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "aarch64", sha256: "d42b3054f8b2eb39d2a0f90700e42fcaf7d2d8e73d3ef0a1ae8cdee7a57fc016"},
      {arch: "x86_64", sha256: "84c6536f133d7c34b1828383343f818ae66c6324277e3142ca0985148f39e983"},
    ],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/e/{release_commit}/LICENSE => licenses",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "2219bd077196bf2832c8e63b564b8969edf51f7656068184b4c675fe27e29c06"},
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/e", kind: "binary"},
  {path: p"usr/share/licenses/e/LICENSE", kind: "file"},
]

## Install the unpacked release executable as `usr/bin/e` and the license text beside other packages' licenses.
export proc install_release(release: Path, license_dir: Path, arch: Str, dest: Path) [fs, error] {
  let source = fp"{release}/e-{arch}-unknown-linux-musl-static"

  guard source.exists() else {
    fail f"e release archive is missing e-{arch}-unknown-linux-musl-static"
  }

  fs.install(source, fp"{dest}/usr/bin/e", 0o755, parents: true, overwrite: true)

  for license in licenses {
    fs.install(fp"{license_dir}/{license}", fp"{dest}/usr/share/licenses/e/{license}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the e package from the staged release archive.
export proc build(dest: Path) [fs, env, error] {
  install_release(p"e", p"licenses", pm_util.target_arch()?, dest)
}
