##! XSH module `laputa-seat` package and build operations.
## Package recipe export.
export const name = "laputa-seat"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1"

## Package recipe export.
export const rel = "1"

## Package recipe export.
export let deps = []

## Package recipe export.
export let mkdeps_host = []

## The service is an XSH program that xinit runs. The device service in baselayout gives the nodes their groups first.
export const runtime_only_deps = ["baselayout", "xinit", "xsh"]

type Installed = {source: Path, target: Path, mode: Int}

let installed = [
  Installed(source: p"seat.xsh", target: p"usr/lib/laputa-seat/seat.xsh", mode: 0o755),
  Installed(source: p"console.xsh", target: p"usr/lib/laputa-seat/console.xsh", mode: 0o644),
  Installed(source: p"device.xsh", target: p"usr/lib/laputa-seat/device.xsh", mode: 0o644),
  Installed(source: p"seat-service.xsh", target: p"usr/lib/xinit/services/seat.xsh", mode: 0o644),
]

## Package recipe export.
export let upstream_sources = [
  {source: item.source, kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]}
  for item in installed
]

## Package recipe export.
export let filetree = [{path: item.target, kind: "file"} for item in installed]

## Package recipe export.
export proc build(dest: Path) [fs, error] {
  for item in installed {
    fs.install(item.source, fp"{dest}/{item.target}", item.mode, parents: true, overwrite: true)
  }
}
