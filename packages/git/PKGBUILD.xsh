##! Git, installed from the checksum-pinned git-build release archive.
##! Laputa builds no Git; the archive is the only source.

## Package name.
export const name = "git"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The Git version named by the release archive, `git-VERSION-<triple>.tar.xz`.
export const ver = "2.56.0"

## Package release revision.
export const rel = "1"

## The archive executables are static-pie; they link no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## `git-remote-https` reads the system certificate bundle.
export const runtime_only_deps = ["ca-certificates"]

## Preserve the released binaries without stripping.
export const nostrip = true

const release_tag = "release-ce37e7876c0f365862c09b57805363e41acd6560"
const release_sha256_x86_64 = "6030e17c66f54c8a28076234dcb461c1ea939b6fa07c4a3f85cecebf22d4d66e"
const release_sha256_aarch64 = "637d15cf3383ceabcf141755b91f1da1806157e5880d29bc13fa3665d51fae6a"

## The release archive has no top-level directory: `bin/`, `libexec/git-core/` and
## `share/git-core/templates/`. Git finds its helpers relative to `bin/git`.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/git-build/releases/download/{release_tag}/git-VERSION-ARCH-unknown-linux-musl.tar.xz => git",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "aarch64",
        sha256: release_sha256_aarch64,
      },
      {
        arch: "x86_64",
        sha256: release_sha256_x86_64,
      },
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/git", kind: "binary"},
  {path: p"usr/bin/git-receive-pack", kind: "symlink"},
  {path: p"usr/bin/git-shell", kind: "binary"},
  {path: p"usr/bin/git-upload-archive", kind: "symlink"},
  {path: p"usr/bin/git-upload-pack", kind: "symlink"},
  {path: p"usr/bin/scalar", kind: "binary"},
  {path: p"usr/libexec/git-core/git", kind: "symlink"},
  {path: p"usr/libexec/git-core/git-http-backend", kind: "binary"},
  {path: p"usr/libexec/git-core/git-merge-octopus", kind: "file"},
  {path: p"usr/libexec/git-core/git-merge-one-file", kind: "file"},
  {path: p"usr/libexec/git-core/git-merge-resolve", kind: "file"},
  {path: p"usr/libexec/git-core/git-receive-pack", kind: "symlink"},
  {path: p"usr/libexec/git-core/git-remote-http", kind: "binary"},
  {path: p"usr/libexec/git-core/git-remote-https", kind: "symlink"},
  {path: p"usr/libexec/git-core/git-sh-i18n", kind: "file"},
  {path: p"usr/libexec/git-core/git-sh-i18n--envsubst", kind: "binary"},
  {path: p"usr/libexec/git-core/git-sh-setup", kind: "file"},
  {path: p"usr/libexec/git-core/git-shell", kind: "binary"},
  {path: p"usr/libexec/git-core/git-submodule", kind: "file"},
  {path: p"usr/libexec/git-core/git-submodule--helper", kind: "symlink"},
  {path: p"usr/libexec/git-core/git-upload-archive", kind: "symlink"},
  {path: p"usr/libexec/git-core/git-upload-pack", kind: "symlink"},
  {path: p"usr/libexec/git-core/scalar", kind: "symlink"},
  {path: p"usr/share/git-core", kind: "tree"},
]

## Install the unpacked release archive under `dest/usr`, keeping its symlinks. A release
## without `bin/git` fails the build, so an unusable archive never produces a package.
export proc install_release(release: Path, dest: Path) [fs, error] {
  guard fp"{release}/bin/git".exists() else {
    fail "git release archive is missing bin/git"
  }

  let _ = fs.copy_tree(release, fp"{dest}/usr", parents: true, overwrite: true)?
}

## Build and install the git package from the staged release archive.
export proc build(dest: Path) [fs, error] {
  install_release(p"git", dest)
}
