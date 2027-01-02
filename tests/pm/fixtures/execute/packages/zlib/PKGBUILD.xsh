##! Executor bootstrap policy fixture for the musl bootstrap edge's zlib dependency.
## Package name.
export let name = "zlib"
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
export let filetree = [{path: p"usr/share/zlib-fixture.txt", kind: "file"}]

## Writes the payload.
export proc build(dest: Path) [fs, error] -> Result[Unit, Error] {
  let target = fp"{dest}/usr/share/zlib-fixture.txt"
  target.parent().mkdir()?
  target.write("zlib fixture\n")?
}
