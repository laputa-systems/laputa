##! The `linux` kernel with exec and fork trace events, for qualification guests only: the execution census boots it with `-kernel` and no profile installs it.
##! It runs the `linux` recipe's own build on the same tarball and configuration, plus `files/exec-trace.fragment`.
use packages.upstream_pins

## Exported declaration `name`.
export const name = "linux-exec-trace"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The kernel release; `linux` pins the same tarball.
export const ver = upstream_pins.linux_kernel_version

## Exported declaration `rel`.
export const rel = "1"

## The census runs the Workstation guest on x86_64 only.
export const architectures = ["x86_64"]

## Exported declaration `deps`.
export const deps: List[Str] = []

## Exported declaration `mkdeps_host`.
export const mkdeps_host = ["llvm-toolchain", "flex", "bison"]

## Exported declaration `nostrip`.
export const nostrip = true

# To regenerate files/exec-trace.fragment after a change to the shipped configuration: enable FTRACE and
# ENABLE_DEFAULT_TRACERS in a copy of it with the kernel's scripts/config, run olddefconfig on the copy and on the
# original as packages/linux/PKGBUILD.xsh describes, and keep the CONFIG_ lines only the copy has.
## Exported declaration `upstream_sources`.
export let upstream_sources = [
  upstream_pins.linux_kernel_source,
  {
    source: p"repository/packages/linux => .laputa-inputs/linux",
    kind: "auto",
    architectures: ["x86_64"],
    checksums: [{arch: "x86_64", sha256: "SKIP"}],
  },
  {
    source: p"files/exec-trace.fragment => .laputa-inputs",
    kind: "auto",
    architectures: ["x86_64"],
    checksums: [{arch: "x86_64", sha256: "972c9161961737438be62ea416404f11607f04a566dbe5bae65d335d188abc37"}],
  },
]

## Exported declaration `filetree`.
export const filetree = [{path: p"boot", kind: "tree"}, {path: p"usr", kind: "tree"}]

## Give the `linux` build its inputs where its own recipe stages them, with the tracing options appended to its configuration.
export proc build(dest: Path) [fs, process, env, error] {
  let source = fs.cwd()?
  let inputs = fp"{source}/.laputa-inputs"
  let recipe = fp"{inputs}/linux"
  for directory in [fp"{recipe}/files", fp"{recipe}/files/generated"] {
    for entry in fs.children(directory)? {
      entry.path.copy(to: fp"{source}/{entry.name}", overwrite: true) when entry.kind == "file"
    }
  }

  let config = "files/config/x86_64/base-x86_64.fragment"
  let shipped = fp"{recipe}/{config}".read_text()?
  let traced = fp"{inputs}/exec-trace.fragment".read_text()?
  let combined = fp"{inputs}/{config}"
  combined.parent.mkdir()
  combined.write(f"{shipped}\n{traced}")
  let xsh = process.which("xsh")?
  env ({XSH_PM_RECIPE_DIR: recipe}) { run $xsh fp"{recipe}/PKGBUILD-build.xsh" "--" $dest }
}
