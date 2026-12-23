##! fz, the fuzzy picker, installed from the checksum-pinned release archive of laputa-systems/fz.
##! Laputa builds no fz; the archive is the only source.

use pm.util as pm_util

## Package name.
export const name = "fz"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The version the release executable reports.
export const ver = "0.1.0"

## Package release revision.
export const rel = "1"

## The archive executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping.
export const nostrip = true

const release_commit = "83cb523f9b929bc8923c67a82231f63996522c03"
const licenses = ["LICENSE"]

## The release archive holds one executable, `fz-ARCH-unknown-linux-musl-static`, and no license, so the license comes from the commit the release was built from.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/fz/releases/download/release-{release_commit}/fz-ARCH-unknown-linux-musl-static.tar.xz => fz",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "aarch64", sha256: "04a87c6df7e09aaa092f8d149db5757cba1f85623cf6e5d1b171e965ab1de323"},
      {arch: "x86_64", sha256: "033c4f4955db75f067baef15ca17ea47375818485bb1632ad171afee1d1501ed"},
    ],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/fz/{release_commit}/LICENSE => licenses",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "4f13fd12e890f80db67d2cc489b5f982e7713434c2ed3987b7e6ad05211a79b2"},
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/fz", kind: "binary"},
  {path: p"usr/share/licenses/fz/LICENSE", kind: "file"},
]

## Install the unpacked release executable as `usr/bin/fz` and the license text beside other packages' licenses.
export proc install_release(release: Path, license_dir: Path, arch: Str, dest: Path) [fs, error] {
  let source = fp"{release}/fz-{arch}-unknown-linux-musl-static"

  guard source.exists() else {
    fail f"fz release archive is missing fz-{arch}-unknown-linux-musl-static"
  }

  fs.install(source, fp"{dest}/usr/bin/fz", 0o755, parents: true, overwrite: true)

  for license in licenses {
    fs.install(fp"{license_dir}/{license}", fp"{dest}/usr/share/licenses/fz/{license}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the fz package from the staged release archive.
export proc build(dest: Path) [fs, env, error] {
  install_release(p"fz", p"licenses", pm_util.target_arch()?, dest)
}
