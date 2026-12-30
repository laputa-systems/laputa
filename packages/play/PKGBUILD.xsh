##! Package recipe metadata and build operations.
## Package recipe export.
export const name = "play"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "0.43.6"

## Package recipe export.
export const rel = "1"

## The architectures with a published Linux musl release.
export const architectures = ["aarch64", "x86_64"]

## Runtime link inputs of the player and its private FFmpeg libraries.
export const deps = [
  "musl",
  "freetype",
  "harfbuzz",
  "libdrm",
  "libva",
  "rust-fontconfig",
  "vulkan-loader",
  "wayland-libs-client",
]

## Subtitles and the on-screen controller look up a font at run time.
export const runtime_only_deps = ["font-ttf-dejavu-sans"]

## Package recipe export.
export const mkdeps_host: List[Str] = []

## The release archive holds the player, its stripped FFmpeg 9.1 runtime and copies of system libraries.
export const upstream_sources = [
  {
    source: p"https://github.com/joshuarli/play/releases/download/vVERSION/player-ARCH-linux-musl.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "aarch64", sha256: "d0c7e14b827814a598d93a254911480c883560fb1a43b420b08442a4941564ff"},
      {arch: "x86_64", sha256: "766a8b4501ccd5a6c6b789d6d845feb3d0f1f31b5c3946f614c2c8de9c0fe586"},
    ],
  },
]

# The player loads only these two and needs the FFmpeg it was built with, which is newer than the `ffmpeg` package.
const ffmpeg_libraries = ["libavcodec.so.63", "libavutil.so.61"]
const notices = ["FFmpeg-COPYING.LGPLv2.1", "dav1d-COPYING", "zlib-LICENSE"]

## Package recipe export.
export let filetree = [
  {path: p"usr/bin/player", kind: "symlink"},
  {path: p"usr/lib/play/bin/player", kind: "binary"},
  @[{path: fp"usr/lib/play/lib/{name}", kind: "binary"} for name in ffmpeg_libraries],
  @[{path: fp"usr/share/licenses/play/{name}", kind: "file"} for name in notices],
]

## The player finds its libraries through `$ORIGIN/../lib`.
export proc build(dest: Path) [fs, error] {
  let private = fp"{dest}/usr/lib/play"
  fs.install(p"bin/player", private / "bin/player", 0o755, parents: true, overwrite: true)
  for name in ffmpeg_libraries {
    fs.install(fp"lib/{name}", private / "lib" / name, 0o755, parents: true, overwrite: true)
  }
  for name in notices {
    fs.install(fp"licenses/{name}", fp"{dest}/usr/share/licenses/play/{name}", 0o644, parents: true, overwrite: true)
  }
  fp"{dest}/usr/bin".mkdir(parents: true)
  fp"{dest}/usr/bin/player".symlink(to: p"../lib/play/bin/player")
}
