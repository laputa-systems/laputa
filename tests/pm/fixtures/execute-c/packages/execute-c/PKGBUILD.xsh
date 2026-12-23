##! Executor fixture whose payload records the compiler command Buildlib's C build module generates.
use vmlib.c_build as make

## Package name.
export let name = "execute-c"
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
export let filetree = [{path: p"usr/share/execute-c.txt", kind: "file"}]

## Compiles one source with a compiler that writes its arguments to the object file.
export proc build(dest: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let cc = path.absolute(p"recording-cc")?
  cc.write(
    """#!/bin/sh
arguments=$*
while [ $# -gt 1 ]; do
  case $1 in -o) object=$2 ;; -MF) depfile=$2 ;; esac
  shift
done
printf '%s\n' "$arguments" > "$object"
: > "$depfile"
""",
    mode: 0o755,
  )?
  p"main.c".write("int main(void) { return 0; }\n")?
  let compiled = make.compile_c_tasks(cc, "x86_64-linux-musl", [], [], [], p".", [p"main.c"], p"obj")
  make.run_tasks(compiled.tasks, 1)?
  fs.install(compiled.objects[0], fp"{dest}/usr/share/execute-c.txt", 0o644, parents: true, overwrite: true)?
}
