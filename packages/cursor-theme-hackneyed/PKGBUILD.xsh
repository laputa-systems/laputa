##! Pointer pictures for programs that draw their own pointer, as the default Xcursor theme.
## Package name.
export const name = "cursor-theme-hackneyed"
## Package kind.
export const package_kind = "payload"
## Upstream theme version.
export const ver = "0.9.3"
## Package revision.
export const rel = "1"
## Runtime dependencies.
export let deps = []
## Build dependencies.
export let mkdeps_host = []
## Upstream's finished 24 pixel theme, and the license text, which that archive leaves out, from the release's commit.
export const upstream_sources = [
  {source: p"https://gitlab.com/-/project/6703061/uploads/2610dde7a179b3c1630b84f5a376928f/Hackneyed-24px-VERSION-right-handed.tar.bz2 => theme", kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "c8daff738f4bdd3318ea656d6ba283288e5e97b6a15c4eaa2636330807790dd5"}]},
  {source: p"https://gitlab.com/Enthymeme/hackneyed-x11-cursors/-/raw/6cb96737d5566e36fadf4526fb374778cbb114c7/LICENSE => license", kind: "file", architectures: ["all"], checksums: [{arch: "all", sha256: "f3850afff58a05205796f317e3e753b73fda50c89e8d81a03c639689f6aeaf1d"}]},
]

const theme = p"usr/share/icons/Hackneyed"

## The shapes a page or a program asks for by the CSS cursor names. A program loads every file of the theme, so no others are installed.
export const shapes = [
  "default", "pointer", "text", "vertical-text", "move", "all-scroll", "grab", "grabbing", "crosshair", "cell", "wait", "progress",
  "help", "context-menu", "not-allowed", "no-drop", "copy", "alias", "zoom-in", "zoom-out", "ew-resize", "ns-resize", "nwse-resize",
  "nesw-resize", "col-resize", "row-resize", "n-resize", "e-resize", "s-resize", "w-resize", "ne-resize", "nw-resize", "se-resize",
  "sw-resize",
]

## The X11 names of the same shapes, which programs without the CSS names ask for.
export const x11_names = [
  {name: "left_ptr", shape: "default"},
  {name: "xterm", shape: "text"},
  {name: "hand1", shape: "pointer"},
  {name: "hand2", shape: "pointer"},
  {name: "watch", shape: "wait"},
  {name: "left_ptr_watch", shape: "progress"},
  {name: "question_arrow", shape: "help"},
  {name: "fleur", shape: "move"},
  {name: "sb_h_double_arrow", shape: "ew-resize"},
  {name: "sb_v_double_arrow", shape: "ns-resize"},
  {name: "top_side", shape: "n-resize"},
  {name: "right_side", shape: "e-resize"},
  {name: "bottom_side", shape: "s-resize"},
  {name: "left_side", shape: "w-resize"},
  {name: "top_right_corner", shape: "ne-resize"},
  {name: "top_left_corner", shape: "nw-resize"},
  {name: "bottom_right_corner", shape: "se-resize"},
  {name: "bottom_left_corner", shape: "sw-resize"},
]

## Installed files. A program without a theme setting looks for the theme "default".
export let filetree = [
  @[{path: fp"{theme}/cursors/{shape}", kind: "file"} for shape in shapes],
  @[{path: fp"{theme}/cursors/{entry.name}", kind: "symlink"} for entry in x11_names],
  {path: p"usr/share/icons/default", kind: "symlink"},
  {path: p"usr/share/licenses/cursor-theme-hackneyed/LICENSE", kind: "file"},
]

## Install the shapes, their X11 names and the license, and make the theme the default one.
export proc build(dest: Path) [fs, error] {
  let cursors = fp"{dest}/{theme}/cursors"
  for shape in shapes {
    fs.install(fp"theme/cursors/{shape}".resolve()?, fp"{cursors}/{shape}", 0o644, parents: true, overwrite: true)
  }
  for entry in x11_names {
    fp"{cursors}/{entry.name}".symlink(to: fp"{entry.shape}")
  }
  fp"{dest}/usr/share/icons/default".symlink(to: p"Hackneyed")
  fs.install(p"license/LICENSE", fp"{dest}/usr/share/licenses/cursor-theme-hackneyed/LICENSE", 0o644, parents: true, overwrite: true)
}
