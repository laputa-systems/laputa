##! The opt-in x86-64 desktop browser. PM verifies the combined static executable before staging it.

## Package name.
export const name = "manganese"
## Payload classification.
export const package_kind = "payload"
## Candidate version.
export const ver = "0.1.0"
## Package revision.
export const rel = "3"
## Architectures with a qualified static link.
export const architectures = ["x86_64"]
## Preserve the exact verified browser through packaging.
export const nostrip = true
## Runtime dependencies.
export let deps = []
## Build dependencies.
export let mkdeps_host = []
## Local candidate from the paired browser qualification.
export const upstream_sources = [
  {
    source: p"repository/.out/manganese/manganese",
    kind: "auto",
    architectures: ["x86_64"],
    checksums: [{arch: "x86_64", sha256: "8d8cef401b4f5b172d919652a669032661d609db80028fa4e2d20427c6dcd2e8"}],
  },
]
## The browser, renderer and network service share one executable.
export const filetree = [{path: p"usr/bin/manganese", kind: "binary"}]

## Install the checked input without relinking or stripping it.
export proc build(dest: Path) [fs, error] {
  fs.install(p"manganese", fp"{dest}/usr/bin/manganese", 0o755, parents: true, overwrite: true)
}
