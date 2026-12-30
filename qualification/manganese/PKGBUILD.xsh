##! The opt-in x86-64 desktop browser. PM verifies the combined static executable before staging it.

## Package name.
export const name = "manganese"
## Payload classification.
export const package_kind = "payload"
## Candidate version.
export const ver = "0.1.0"
## Package revision.
export const rel = "6"
## Architectures with a qualified static link.
export const architectures = ["x86_64"]
## Preserve the exact verified browser through packaging.
export const nostrip = true
## Runtime dependencies.
export let deps = []
## Build dependencies.
export let mkdeps_host = []
## Published Crabc executable staged for offline qualification.
export const upstream_sources = [
  {
    source: p"repository/.out/manganese/manganese",
    kind: "auto",
    architectures: ["x86_64"],
    checksums: [{arch: "x86_64", sha256: "6dca7b7386fd1b0ccb1e1c09d0f4b34a07bf635645ead6cdf6ca92cf9de403ba"}],
  },
]
## The browser, renderer and network service share one executable.
export const filetree = [{path: p"usr/bin/manganese", kind: "binary"}]

## Install the checked input without relinking or stripping it.
export proc build(dest: Path) [fs, error] {
  fs.install(p"manganese", fp"{dest}/usr/bin/manganese", 0o755, parents: true, overwrite: true)
}
