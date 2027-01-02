##! The OxiSH SSH server and session helper, installed from the checksum-pinned ssh-build release
##! archive. `oxish-keygen` installs the key generator and `oxish-client` the clients of the same release.
##! Laputa builds no SSH implementation; the archive is the only source.
use packages.oxish-keygen.PKGBUILD as keygen
use packages.upstream_pins

## Package name.
export const name = "oxish"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The `oxish` product version named by the release archive, `oxish-VERSION-<triple>.tar.xz`.
export const ver = upstream_pins.oxish_version

## Package release revision.
export const rel = "4"

## The archive executables are static-pie; they link no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## The service modules are xinit services and the host-key oneshot runs under `xsh`.
export const runtime_only_deps = ["oxish-keygen", "xinit", "xsh"]

## Preserve the released binaries without stripping; the archive provenance names their digests.
export const nostrip = true

## The release archive and the two service modules.
export let upstream_sources = [
  upstream_pins.oxish_release_source,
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
    source: p"hostkey.xsh",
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

## Installed package file tree.
export const filetree = [
  {
    path: p"usr/bin/oxish-server",
    kind: "binary",
  },
  {
    path: p"usr/bin/oxish-session",
    kind: "binary",
  },
  {
    path: p"usr/lib/xinit/services/oxish.xsh",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/oxish-hostkey.xsh",
    kind: "file",
  },
  {
    path: p"usr/share/oxish/LICENSE-APACHE",
    kind: "file",
  },
  {
    path: p"usr/share/oxish/LICENSE-MIT",
    kind: "file",
  },
  {
    path: p"usr/share/oxish/THIRD-PARTY.md",
    kind: "file",
  },
  {
    path: p"usr/share/oxish/provenance.json",
    kind: "file",
  },
]

const executables: List[keygen.Executable] = [
  {member: "oxish-server", installed: "oxish-server"},
  {member: "oxish-session", installed: "oxish-session"},
]

## Install an unpacked release archive (`release/bin/<executable>`, the licenses and
## `provenance.json`) and the two service modules from `files` under `dest`. A missing
## member fails the build, so a release that drops an executable never produces a package.
export proc install_release(release: Path, files: Path, dest: Path) [fs, error] {
  keygen.install_executables(release, dest, name, executables)

  fs.install(fp"{files}/service.xsh", fp"{dest}/usr/lib/xinit/services/oxish.xsh", 0o644, parents: true, overwrite: true)
  fs.install(
    fp"{files}/hostkey.xsh",
    fp"{dest}/usr/lib/xinit/services/oxish-hostkey.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )
}

## Build and install the oxish package from the staged release archive.
export proc build(dest: Path) [fs, error] {
  install_release(p"oxish", p".", dest)
}
