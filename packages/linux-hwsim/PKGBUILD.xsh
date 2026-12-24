##! The `linux` kernel with simulated Wi-Fi radios, for qualification guests only: the Wi-Fi proof boots it with `-kernel` and no profile installs it.
##! It runs the `linux` recipe's own build on the same tarball and configuration, with `CONFIG_MAC80211_HWSIM` on. Built in, that option gives every machine two radios that don't exist, so the shipped kernel must not have it.
use packages.upstream_pins

## Exported declaration `name`.
export const name = "linux-hwsim"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The kernel release; `linux` pins the same tarball.
export const ver = upstream_pins.linux_kernel_version

## Exported declaration `rel`.
export const rel = "1"

## The Wi-Fi proof runs the Workstation guest on x86_64 only.
export const architectures = ["x86_64"]

## Exported declaration `deps`.
export const deps: List[Str] = []

## Exported declaration `mkdeps_host`.
export const mkdeps_host = ["llvm-toolchain", "flex", "bison"]

## Exported declaration `nostrip`.
export const nostrip = true

## Exported declaration `upstream_sources`.
export let upstream_sources = [
  upstream_pins.linux_kernel_source,
  {
    source: p"repository/packages/linux => .laputa-inputs/linux",
    kind: "auto",
    architectures: ["x86_64"],
    checksums: [{arch: "x86_64", sha256: "SKIP"}],
  },
]

## Exported declaration `filetree`.
export const filetree = [{path: p"boot", kind: "tree"}, {path: p"usr", kind: "tree"}]

## Give the `linux` build its inputs where its own recipe stages them, with the simulated radios switched on.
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
  let off = "# CONFIG_MAC80211_HWSIM is not set\n"
  let shipped = fp"{recipe}/{config}".read_text()?
  guard off in shipped else { fail "the shipped configuration does not switch CONFIG_MAC80211_HWSIM off" }
  let simulated = fp"{inputs}/{config}"
  simulated.parent.mkdir()
  simulated.write(shipped.replace(off, with: "CONFIG_MAC80211_HWSIM=y\n"))
  let xsh = process.which("xsh")?
  env ({XSH_PM_RECIPE_DIR: recipe}) { run $xsh fp"{recipe}/PKGBUILD-build.xsh" "--" $dest }
}
