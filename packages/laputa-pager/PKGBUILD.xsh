##! Package recipe for the pager: the `less` command that people, mandoc, git and gh start.
## Package name.
export const name = "laputa-pager"

## Payload package.
export const package_kind = "payload"

## Package version.
export const ver = "1"

## Package release.
export const rel = "1"

## No libraries.
export let deps = []

## The pager is XSH.
export const runtime_only_deps = ["xsh"]

## No host build tools.
export let mkdeps_host = []

const modules = ["less.xsh", "document.xsh", "text.xsh"]

## The pager lives in this directory.
export let upstream_sources = [
  {source: fp"{file}", kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]}
  for file in modules
]

## The command is a link, so the script finds its modules beside itself.
export let filetree = [
  {path: p"usr/bin/less", kind: "symlink"},
  @[{path: fp"usr/lib/laputa-pager/{file}", kind: "file"} for file in modules],
]

## Installs the script, its modules and the command.
export proc build(dest: Path) [fs, error] {
  for file in modules {
    let mode = if file == "less.xsh" { 0o755 } else { 0o644 }
    fs.install(fp"{file}", fp"{dest}/usr/lib/laputa-pager/{file}", mode, parents: true, overwrite: true)
  }
  fp"{dest}/usr/bin".mkdir()
  fp"{dest}/usr/bin/less".symlink(to: p"../lib/laputa-pager/less.xsh")
}
