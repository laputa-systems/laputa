##! Experimental native XTTY candidate. The local input participates in PM identity.
use pm.util as pm_util

## Terminal package identity.
export const name = "xtty"
## Static executable and terminfo.
export const package_kind = "payload"
## Upstream candidate version.
export const ver = "0.1.0"
## Recipe revision.
export const rel = "1"
## Wayland and the engine are statically linked.
export const deps: List[Str] = []
## Keyboard rules for the compositor and shared client.
export const runtime_only_deps = ["xkeyboard-config"]
## Compile the description from this executable.
export const mkdeps_host = ["tic"]
## Stage only trusted local builds until the producer publishes both targets.
export const upstream_sources = [
  {source: p"xtty-ARCH => candidate", kind: "file", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]},
]
## Runtime files.
export const filetree = [
  {path: p"usr/bin/xtty", kind: "binary"},
  {path: p"usr/share/terminfo", kind: "tree"},
]

## Build on the target architecture so the installed terminal supplies its own terminfo.
export proc build(dest: Path) [fs, process, env, error] {
  let arch = pm_util.target_arch()?
  guard arch == pm_util.build_arch()? else { fail "xtty requires a native package build" }
  let input = fp"candidate/xtty-{arch}"
  guard input.is_file() else { fail f"stage a trusted XTTY build at packages/xtty/xtty-{arch}" }
  let binary = dest / "usr/bin/xtty"
  fs.install(input, binary, 0o755, parents: true, overwrite: true)
  let version = run.text $binary "--version"
  guard version.trim() == f"xtty {ver}" else { fail "wrong XTTY version" }
  let info = run.text $binary "--terminfo"
  p"xtty.info".write(info)
  let tic = process.which("tic")?
  let database = dest / "usr/share/terminfo"
  database.mkdir()
  run $tic -x -o $database "xtty.info"
}
