##! Buildlib's standalone XSH modules, installed from the checksum-pinned release archive.
##! Laputa packages no Python wheel; the archive is the only source.

## Package name.
export const name = "buildlib"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The Buildlib version the release was cut from.
export const ver = "0.16.1"

## Package release revision.
export const rel = "3"

## The modules are XSH sources; they link nothing.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## The modules run under the installed `xsh`.
export const runtime_only_deps = ["xsh"]

const release_tag = "release-ef0be031244793fd40dc6b1e00a9ddc3bfa83d2d"

## The release archive holds the top-level modules as regular files. `ci/vm-module.lock`
## pins this same release for the host's `vmlib/vm.xsh`.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/buildlib/releases/download/{release_tag}/buildlib-xsh.zip => buildlib",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "53471bac97791290c5c38bb7619cfe767f4ebf4310ba6424fb5ae774fd4a37c3",
      },
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/lib/buildlib", kind: "tree"},
]

## Install the unpacked modules under `usr/lib/buildlib`. A release without `vm.xsh` or
## `buildlib.xsh` fails the build, so an unusable archive never produces a package.
export proc install_release(release: Path, dest: Path) [fs, error] {
  for required in ["buildlib.xsh", "vm.xsh"] {
    guard fp"{release}/{required}".exists() else {
      fail f"buildlib release archive is missing {required}"
    }
  }

  let _ = fs.copy_tree(release, fp"{dest}/usr/lib/buildlib", parents: true, overwrite: true)?
}

## Build and install the buildlib package from the staged release archive.
export proc build(dest: Path) [fs, error] {
  install_release(p"buildlib", dest)
}
