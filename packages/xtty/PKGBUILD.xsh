##! Static XTTY desktop terminal and its matching terminfo.
use pm.types

## Package identity.
export const name = "xtty"
## Prebuilt executable and data.
export const package_kind = "payload"
## XTTY workspace version.
export const ver = "0.1.0"
## Workstation package revision.
export const rel = "4"
## The executable has no shared library dependencies.
export const deps: List[Str] = []
## Unpacking uses the package manager alone.
export const mkdeps_host: List[Str] = []
## Keyboard maps loaded by the Wayland client.
export const runtime_only_deps = ["xkeyboard-config"]

## Native Crabc builds from the same qualification run (release-9e3b3d6c sysroots).
export const upstream_sources = [
  {
    source: p"https://github.com/laputa-systems/xtty/releases/download/release-25e73d1253f199e799e541c5b35470f39484c6c9/xtty-ARCH-linux-crabc.tar.xz => xtty",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "x86_64", sha256: "16449e16290611b6f2d10fc99015397fcb75f851f83477bd1ccbe7b4821b6aa7"},
      {arch: "aarch64", sha256: "3b1ea4567130992ca34dd00fdc76c90be5c563474689e4def4f4d4289ed9eeb7"},
    ],
  },
]

## The terminal owns the entry compiled from its embedded source.
export const filetree = [
  {path: p"usr/bin/xtty", kind: "binary"},
  {path: p"usr/share/terminfo/x/xterm-ghostty", kind: "file"},
  {path: p"usr/share/terminfo/g/ghostty", kind: "symlink"},
  {path: p"usr/share/licenses/xtty", kind: "tree"},
]

## Install from the verified archive without running target code.
export proc build(dest: Path) [fs, error] {
  let tars = fs.walk(p".", gitignore: false)? |> where .kind == "file" and .ext == "xz"
  guard tars.len() == 1 else {
    return Err(types.PmError.PackageContract(f"xtty: expected one archive, found {tars.len()}"))
  }
  tempdir unpacked {
    archive.extract(tars[0].path, unpacked, .Tar, compression: .Xz, collision: .Replace)
    fs.install(fp"{unpacked}/xtty/bin/xtty", fp"{dest}/usr/bin/xtty", 0o755, parents: true, overwrite: true)
    for tree in ["terminfo", "licenses/xtty"] {
      let _ = fs.copy_tree(fp"{unpacked}/xtty/share/{tree}", fp"{dest}/usr/share/{tree}", parents: true, overwrite: true)?
    }
  }
}
