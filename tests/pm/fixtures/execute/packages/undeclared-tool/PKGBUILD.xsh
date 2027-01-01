##! Executor fixture that resolves an undeclared build tool from PATH.
## Package name.
export let name = "undeclared-tool"
## Payload kind.
export let package_kind = "payload"
## Package version.
export let ver = "1.0.0"
## Package release.
export let rel = "1"
## No runtime dependencies.
export let deps = []
## No declared build-host dependencies.
export let mkdeps_host = []
## No build-target dependencies.
export let mkdeps_target = []
## No upstream source inputs.
export let upstream_sources = []
## Declared output.
export let filetree = [{path: p"usr/share/undeclared-tool.txt", kind: "file"}]

## Resolves `cmake` without declaring it in `mkdeps_host`.
export proc build(dest: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let cmake = process.which("cmake")?
  let target = fp"{dest}/usr/share/undeclared-tool.txt"
  target.parent.mkdir()?
  target.write(f"{cmake}\n")?
}
