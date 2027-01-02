##! Executor fixture whose proof needs the explicit proof toolchain's readelf.
## Package name.
export let name = "readelf-proof"
## Payload kind.
export let package_kind = "payload"
## Package version.
export let ver = "1.0.0"
## Package release.
export let rel = "1"
## No runtime dependencies.
export let deps = []
## No build-host dependencies.
export let mkdeps_host = []
## No build-target dependencies.
export let mkdeps_target = []
## No upstream source inputs.
export let upstream_sources = []
## Declared output.
export let filetree = [{path: p"usr/share/readelf-proof.txt", kind: "file"}]

## Writes the payload the proof inspects.
export proc build(dest: Path) [fs, error] -> Result[Unit, Error] {
  let target = fp"{dest}/usr/share/readelf-proof.txt"
  target.parent().mkdir()?
  target.write("payload\n")?
}
