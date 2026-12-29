##! Static XTTY desktop terminal and its matching terminfo.
use pm.types

## Package identity.
export const name = "xtty"
## Prebuilt executable and data.
export const package_kind = "payload"
## XTTY workspace version.
export const ver = "0.1.0"
## Workstation package revision.
export const rel = "3"
## The executable has no shared library dependencies.
export const deps: List[Str] = []
## Unpacking uses the package manager alone.
export const mkdeps_host: List[Str] = []
## Keyboard maps loaded by the Wayland client.
export const runtime_only_deps = ["xkeyboard-config"]

## Native Crabc unwind builds from the same qualification run.
export const upstream_sources = [
  {
    source: p"https://github.com/laputa-systems/xtty/releases/download/release-b7679207baa4727528dd422bf2f98fc1d01c8754/xtty-ARCH-linux-crabc.tar.xz => xtty",
    kind: "file",
    architectures: ["all"],
    checksums: [
      {arch: "x86_64", sha256: "2cd2ab4c54421d85bd3317e234b9615fae1370bd2aa53880ec49f675825e6b3e"},
      {arch: "aarch64", sha256: "13d3642c64ee6629747ed6631f903c913d37e486f248966c4aa3c2fe674b51ea"},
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
