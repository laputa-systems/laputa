##! XSH module `laputa-audio` package and build operations.
## Package recipe export.
export const name = "laputa-audio"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1"

## Package recipe export.
export const rel = "5"

## Package recipe export.
export let deps = []

## Package recipe export.
export let mkdeps_host = []

## The build installs configuration and a service. Programs reach the sound through alsa-lib; the service speaks to the kernel itself.
export const runtime_only_deps = ["alsa-lib", "xinit", "xsh"]

type Installed = {source: Path, target: Path, mode: Int}

let installed = [
  Installed(source: p"asound.conf", target: p"etc/asound.conf", mode: 0o644),
  Installed(source: p"audio.xsh", target: p"usr/lib/laputa-audio/audio.xsh", mode: 0o755),
  @[
    Installed(source: fp"{module}.xsh", target: fp"usr/lib/laputa-audio/{module}.xsh", mode: 0o644)
    for module in ["levels", "mix", "route", "sound", "speaker"]
  ],
  Installed(source: p"volume.xsh", target: p"usr/lib/laputa-audio/volume.xsh", mode: 0o755),
  Installed(source: p"audio-service.xsh", target: p"usr/lib/xinit/services/audio.xsh", mode: 0o644),
]

## Package recipe export.
export let upstream_sources = [
  {source: item.source, kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]}
  for item in installed
]

## Package recipe export.
export let filetree = [
  {path: p"var/lib/laputa-audio", kind: "tree"},
  @[{path: item.target, kind: "file"} for item in installed],
  {path: p"usr/bin/volume", kind: "symlink"},
  {path: p"usr/share/alsa/laputa-capture.conf", kind: "symlink"},
]

## Package recipe export.
export proc build(dest: Path) [fs, error] {
  fp"{dest}/var/lib/laputa-audio".mkdir()
  for item in installed {
    fs.install(item.source, fp"{dest}/{item.target}", item.mode, parents: true, overwrite: true)
  }
  fp"{dest}/usr/bin".mkdir()
  fp"{dest}/usr/bin/volume".symlink(to: p"../lib/laputa-audio/volume.xsh")
  fp"{dest}/usr/share/alsa".mkdir()
  fp"{dest}/usr/share/alsa/laputa-capture.conf".symlink(to: p"../../../run/laputa-audio/capture.conf")
}
