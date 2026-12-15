##! Staged package with a link to a runtime-only mount.
## Package name.
export const name = "recipe-staged-symlink"
## Package classification.
export const package_kind = "payload"
## Package version.
export const ver = "1.0.0"
## Package release.
export const rel = "1"
## Package dependencies.
export let deps = []
## Build host dependencies.
export let mkdeps_host = []
## Package source inputs.
export let upstream_sources = []
## Package output kinds.
export let filetree = [
  {path: p"etc/config", kind: "file"},
  {path: p"etc/mtab", kind: "symlink"},
]

## Stage a regular file and a link whose target is mounted at runtime.
export proc build(dest: Path) [fs, error] {
  fp"{dest}/etc".mkdir()
  fp"{dest}/etc/config".write("configured")?
  fp"{dest}/etc/mtab".symlink(to: p"../proc/self/mounts")
}
