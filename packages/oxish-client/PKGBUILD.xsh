##! The owned SSH client, installed as `ssh` from the ssh-build release the `oxish` server package uses.
##! Laputa builds no SSH implementation; the archive is the only source.
use packages.upstream_pins

## Package name.
export const name = "oxish-client"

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

## Preserve the released binaries without stripping; the archive provenance names their digests.
export const nostrip = true

## The one release the client and the server come from.
export let upstream_sources = [upstream_pins.oxish_release_source]

## Installed package file tree. Git looks for `ssh` in its own directory, `/usr/bin`, before `PATH`.
export const filetree = [
  {path: p"usr/bin/oxish-scp", kind: "binary"},
  {path: p"usr/bin/oxish-sftp", kind: "binary"},
  {path: p"usr/bin/ssh", kind: "binary"},
  {path: p"usr/share/oxish-client/LICENSE-APACHE", kind: "file"},
  {path: p"usr/share/oxish-client/LICENSE-MIT", kind: "file"},
  {path: p"usr/share/oxish-client/THIRD-PARTY.md", kind: "file"},
  {path: p"usr/share/oxish-client/provenance.json", kind: "file"},
]

const executables = [
  {member: "oxish", installed: "ssh"},
  {member: "oxish-scp", installed: "oxish-scp"},
  {member: "oxish-sftp", installed: "oxish-sftp"},
]

## Install the clients and the notices of an unpacked release archive under `dest`. A missing member fails the build.
export proc install_release(release: Path, dest: Path) [fs, error] {
  for {member, installed} in executables {
    let source = fp"{release}/bin/{member}"
    guard source.exists() else { fail f"oxish release archive is missing bin/{member}" }
    fs.install(source, fp"{dest}/usr/bin/{installed}", 0o755, parents: true, overwrite: true)
  }

  for document in upstream_pins.oxish_release_documents {
    let source = fp"{release}/{document}"
    guard source.exists() else { fail f"oxish release archive is missing {document}" }
    fs.install(source, fp"{dest}/usr/share/oxish-client/{document}", 0o644, parents: true, overwrite: true)
  }
}

## Build and install the oxish-client package from the staged release archive.
export proc build(dest: Path) [fs, error] {
  install_release(p"oxish", dest)
}
