##! Executor fixture with a binary output that must use the explicit strip tool source.
## Package name.
export let name = "strip-consumer"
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
## Declared binary output.
export let filetree = [{path: p"usr/bin/strip-consumer", kind: "binary"}]

## Writes a target ELF64 shared object with no dynamic entries.
export proc build(dest: Path) [fs, env, error] -> Result[Unit, Error] {
  let arch = e"XSH_PM_TARGET_ARCH" ?? "x86_64"
  let machine = if arch == "aarch64" { 183 } else { 62 }
  var data = bytes.zero(64)?
  data = bytes.with_le(data: data, value: 1179403647, width: 4, offset: 0) ?? data
  data = bytes.with_le(data: data, value: 2, width: 1, offset: 4) ?? data
  data = bytes.with_le(data: data, value: 1, width: 1, offset: 5) ?? data
  data = bytes.with_le(data: data, value: 3, width: 2, offset: 16) ?? data
  data = bytes.with_le(data: data, value: machine, width: 2, offset: 18) ?? data
  fp"{dest}/usr/bin".mkdir(parents: true)?
  fp"{dest}/usr/bin/strip-consumer".write(data, mode: 0o755)?
}
