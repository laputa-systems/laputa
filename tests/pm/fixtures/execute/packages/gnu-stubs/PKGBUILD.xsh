##! Executor bootstrap fixture whose build needs the seeded compiler.
## Package name.
export let name = "gnu-stubs"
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
export let filetree = [{path: p"usr/share/gnu-stubs-fixture.txt", kind: "file"}]

## Resolves the seeded compiler from the bootstrap tool source.
export proc build(dest: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let cc = process.which("cc")?
  let target = fp"{dest}/usr/share/gnu-stubs-fixture.txt"
  target.parent().mkdir()?
  target.write(f"{cc.display()}\n")?
}
