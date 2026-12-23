##! fastermod, the binding-aware rename and replace tool, installed from the checksum-pinned release archive of laputa-systems/fastermod.
##! Laputa builds no fastermod; the archive is the only source.

use pm.util as pm_util

## Package name.
export const name = "fastermod"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The version the release executable reports.
export const ver = "0.0.1"

## Package release revision.
export const rel = "1"

## The archive executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping.
export const nostrip = true

const release_commit = "f54710fdc9779c685b0dd3da52d5e2c9f77230dc"
const licenses = ["LICENSE", "LICENSE-APACHE"]

## The release archive holds one executable, `fastermod-ARCH-unknown-linux-musl-static`, and no license, so the license files come from the commit the release was built from.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/fastermod/releases/download/release-{release_commit}/fastermod-ARCH-unknown-linux-musl-static.tar.xz => fastermod",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "aarch64", sha256: "113654d326fd7f79b6c7cbf32d78db891909bb0c69b04e6132316df957bfa469"},
      {arch: "x86_64", sha256: "bcf3781a1693507e99a47989ca52a154d90b102dc7b94fa0e0ace13735c9f63f"},
    ],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/fastermod/{release_commit}/LICENSE => licenses",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "5bfc8ff26766c0e30fcc8c7d775f30ccbe97c61e5f552542ff37512fed7a7dcc"},
    ],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/fastermod/{release_commit}/LICENSE-APACHE => licenses",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"},
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/fastermod", kind: "binary"},
  {path: p"usr/share/licenses/fastermod/LICENSE", kind: "file"},
  {path: p"usr/share/licenses/fastermod/LICENSE-APACHE", kind: "file"},
]

## Install the unpacked release executable as `usr/bin/fastermod` and the license text beside other packages' licenses.
export proc install_release(release: Path, license_dir: Path, arch: Str, dest: Path) [fs, error] {
  let source = fp"{release}/fastermod-{arch}-unknown-linux-musl-static"

  guard source.exists() else {
    fail f"fastermod release archive is missing fastermod-{arch}-unknown-linux-musl-static"
  }

  fs.install(source, fp"{dest}/usr/bin/fastermod", 0o755, parents: true, overwrite: true)

  for license in licenses {
    fs.install(fp"{license_dir}/{license}", fp"{dest}/usr/share/licenses/fastermod/{license}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the fastermod package from the staged release archive.
export proc build(dest: Path) [fs, env, error] {
  install_release(p"fastermod", p"licenses", pm_util.target_arch()?, dest)
}
