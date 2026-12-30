##! XSH module `laputa-doas` package and build operations.
## Package recipe export.
export const name = "laputa-doas"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1"

## Package recipe export.
export const rel = "4"

## Package recipe export.
export let deps = []

## Package recipe export.
export let mkdeps_host = []

## The command and its service are XSH programs. xinit runs the service, and baselayout has the policy.
export const runtime_only_deps = ["baselayout", "xinit", "xsh"]

type Installed = {source: Path, target: Path, mode: Int}

let installed = [
  Installed(source: p"unlock.xsh", target: p"usr/lib/laputa-doas/unlock.xsh", mode: 0o755),
  Installed(source: p"doas.xsh", target: p"usr/lib/laputa-doas/doas.xsh", mode: 0o755),
  Installed(source: p"service.xsh", target: p"usr/lib/laputa-doas/service.xsh", mode: 0o755),
  Installed(source: p"request.xsh", target: p"usr/lib/laputa-doas/request.xsh", mode: 0o755),
  Installed(source: p"start.xsh", target: p"usr/lib/laputa-doas/start.xsh", mode: 0o755),
  Installed(source: p"confine.xsh", target: p"usr/lib/laputa-doas/confine.xsh", mode: 0o644),
  Installed(source: p"policy.xsh", target: p"usr/lib/laputa-doas/policy.xsh", mode: 0o644),
  Installed(source: p"wire.xsh", target: p"usr/lib/laputa-doas/wire.xsh", mode: 0o644),
  Installed(source: p"doas-service.xsh", target: p"usr/lib/xinit/services/doas.xsh", mode: 0o644),
]

## Package recipe export.
export let upstream_sources = [
  {source: item.source, kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]}
  for item in installed
]

## Package recipe export.
export let filetree = [@[{path: item.target, kind: "file"} for item in installed], {path: p"usr/bin/doas", kind: "symlink"}]

## Package recipe export.
export proc build(dest: Path) [fs, error] {
  for item in installed {
    fs.install(item.source, fp"{dest}/{item.target}", item.mode, parents: true, overwrite: true)
  }
  fp"{dest}/usr/bin".mkdir()
  fp"{dest}/usr/bin/doas".symlink(to: p"../lib/laputa-doas/doas.xsh")
}
