##! Executor fixture proof toolchain with a deterministic target ELF reader.
## Package name.
export let name = "llvm-toolchain"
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
## Declared proof tools.
export let filetree = [{path: p"usr/bin/readelf", kind: "file"}]

## Installs a readelf fixture that reports the proof target machine.
export proc build(dest: Path) [fs, error] -> Result[Unit, Error] {
  let target = fp"{dest}/usr/bin/readelf"
  target.parent().mkdir()?
  target.write("""#!/bin/xsh
proc main(...args: List[Str]) {
  print "Machine: AArch64"
}

main(@args)?
""")?
  target.chmod(0o755)?
}
