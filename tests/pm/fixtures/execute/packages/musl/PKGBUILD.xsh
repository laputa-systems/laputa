##! Executor bootstrap fixture whose proof needs the seeded compiler.
## Package name.
export let name = "musl"
## Payload kind.
export let package_kind = "payload"
## Package version.
export let ver = "1.0.0"
## Package release.
export let rel = "1"
## No runtime dependencies.
export let deps = []
## The LLVM dependency is a native bootstrap seed, not a planned package.
export let mkdeps_host = ["llvm-toolchain"]
## No build-target dependencies.
export let mkdeps_target = []
## No upstream source inputs.
export let upstream_sources = []
## Declared output.
export let filetree = [{path: p"usr/share/musl-fixture.txt", kind: "file"}]

## Writes the payload without a compiler; the proof checks the seeded compiler.
export proc build(dest: Path) [fs, error] -> Result[Unit, Error] {
  let target = fp"{dest}/usr/share/musl-fixture.txt"
  target.parent().mkdir()?
  target.write("musl fixture\n")?
}
