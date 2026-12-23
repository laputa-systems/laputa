##! gh, the GitHub CLI, installed from the checksum-pinned release archive of the joshuarli/gh fork.
##! Laputa builds no gh; the archive is the only source.

use pm.util as pm_util

## Package name.
export const name = "gh"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The date of the released commit; the fork numbers no versions and `gh --version` names the release tag.
export const ver = "2026.12.12"

## Package release revision.
export const rel = "1"

## The archive executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping.
export const nostrip = true

const release_commit = "000c2fdf51d520b5a23769c4f5b114fc4c7b4e00"
const licenses = ["LICENSE"]

## The release archive holds one executable, `gh-ARCH-unknown-linux-musl`, and no license, so the license comes from the commit the release was built from.
export let upstream_sources = [
  {
    source: fp"https://github.com/joshuarli/gh/releases/download/release-{release_commit}/gh-ARCH-unknown-linux-musl.tar.xz => gh",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "aarch64", sha256: "5bb4f4533ad42917d31524c623d007b2bdcd07501ca7499172f139aeb5fd0cd1"},
      {arch: "x86_64", sha256: "5fcb6272c2c0b4aa1f1e3bb5b80fdcd8374b2e65b192395f79afe6438e2761be"},
    ],
  },
  {
    source: fp"https://raw.githubusercontent.com/joshuarli/gh/{release_commit}/LICENSE => licenses",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "6da4adc42392c8485e40b4251c7e332fc3352df1947c9ffade71dd60b14a7a4f"},
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/gh", kind: "binary"},
  {path: p"usr/share/licenses/gh/LICENSE", kind: "file"},
]

## Install the unpacked release executable as `usr/bin/gh` and the license text beside other packages' licenses.
export proc install_release(release: Path, license_dir: Path, arch: Str, dest: Path) [fs, error] {
  let source = fp"{release}/gh-{arch}-unknown-linux-musl"

  guard source.exists() else {
    fail f"gh release archive is missing gh-{arch}-unknown-linux-musl"
  }

  fs.install(source, fp"{dest}/usr/bin/gh", 0o755, parents: true, overwrite: true)

  for license in licenses {
    fs.install(fp"{license_dir}/{license}", fp"{dest}/usr/share/licenses/gh/{license}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the gh package from the staged release archive.
export proc build(dest: Path) [fs, env, error] {
  install_release(p"gh", p"licenses", pm_util.target_arch()?, dest)
}
