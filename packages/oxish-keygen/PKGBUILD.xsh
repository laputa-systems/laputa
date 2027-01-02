##! The SSH key generator of the ssh-build release that the `oxish` server and the `oxish-client` packages use.
##! Both depend on it, so a server needs no client and a client needs no server to make a key.
use packages.upstream_pins

## Package name.
export const name = "oxish-keygen"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The `oxish` product version named by the release archive.
export const ver = upstream_pins.oxish_version

## Package release revision.
export const rel = "1"

## The archive executables are static-pie; they link no shared library.
export const deps: List[Str] = []

## Host-side build dependencies: none, the build only installs files.
export const mkdeps_host: List[Str] = []

## Preserve the released binary without stripping; the archive provenance names its digest.
export const nostrip = true

## The one release all three packages come from.
export let upstream_sources = [upstream_pins.oxish_release_source]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/oxish-keygen", kind: "binary"},
  {path: p"usr/share/oxish-keygen/LICENSE-APACHE", kind: "file"},
  {path: p"usr/share/oxish-keygen/LICENSE-MIT", kind: "file"},
  {path: p"usr/share/oxish-keygen/THIRD-PARTY.md", kind: "file"},
  {path: p"usr/share/oxish-keygen/provenance.json", kind: "file"},
]

## An executable of the release archive and the command it is installed as.
export type Executable = {member: Str, installed: Str}

## Install executables and the notices of an unpacked release archive under `dest` for `package`. A missing member fails the build.
export proc install_executables(release: Path, dest: Path, package: Str, executables: List[Executable]) [fs, error] {
  for {member, installed} in executables {
    let source = fp"{release}/bin/{member}"
    guard source.exists() else { fail f"oxish release archive is missing bin/{member}" }
    fs.install(source, fp"{dest}/usr/bin/{installed}", 0o755, parents: true, overwrite: true)
  }

  for document in upstream_pins.oxish_release_documents {
    let source = fp"{release}/{document}"
    guard source.exists() else { fail f"oxish release archive is missing {document}" }
    fs.install(source, fp"{dest}/usr/share/{package}/{document}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the oxish-keygen package from the staged release archive.
export proc build(dest: Path) [fs, error] {
  install_executables(p"oxish", dest, name, [Executable(member: "oxish-keygen", installed: "oxish-keygen")])
}
