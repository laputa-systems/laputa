##! Executor fixture that writes two stderr lines before failing its build.
## Package name.
export let name = "stderr-failure"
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
export let filetree = [{path: p"usr/share/stderr-failure.txt", kind: "file"}]

## Writes two stderr lines, then fails.
export proc build(dest: Path) [fs, env, error] -> Result[Unit, Error] {
  eprint "first stderr line"
  eprint "second stderr line"
  error.fail("intentional stderr failure")?
}
