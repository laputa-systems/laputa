##! The Helium musl desktop browser, installed from the checksum-pinned
##! chromium-build release archive with the release manifest and bundled
##! shared-library closure.
use pm.types

## Package recipe export.
export const name = "helium"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Upstream Helium version.
export const ver = "0.20.3.1"

## Package revision matching the release tag helium-0.20.3.1-r6.
export const rel = "6"

## The released archive exists for x86_64 musl only.
export const architectures = ["x86_64"]

## The executable and its bundled closure link only musl; every other
## DT_NEEDED entry is provided under /usr/lib/helium/lib.
export const deps = ["musl"]

## The launcher is XSH, ALSA reads its configuration tree, and the package
## installs the loader path that resolves the bundled libraries.
export const runtime_only_deps = ["xsh", "alsa-lib"]

## Package recipe export.
export const mkdeps_host: List[Str] = []

## Preserve the released binaries without stripping.
export const nostrip = true

# The pinned release archive SHA-256.
const archive_sha256 = "61788ea583735fca773aae2b4cce76033bbfb8af7ffb1a238cfd648898f8d462"

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://github.com/laputa-systems/chromium-build/releases/download/helium-0.20.3.1-r6/helium-0.20.3.1-r6-linux-x86_64-musl.tar.xz => helium",
    kind: "auto",
    architectures: [
      "x86_64",
    ],
    checksums: [
      {
        arch: "x86_64",
        sha256: archive_sha256,
      },
    ],
  },
]

let elf_paths = """
chrome_sandbox helium helium_crashpad_handler lib/libEGL.so.1 lib/libGLESv2.so.2
lib/libLLVM.so.22.1 lib/libSPIRV-Tools.so lib/libSvtAv1Enc.so.4 lib/libX11-xcb.so.1 lib/libX11.so.6
lib/libXau.so.6 lib/libXdmcp.so.6 lib/libXext.so.6 lib/libXfixes.so.3 lib/libXi.so.6
lib/libaom.so.3 lib/libasound.so.2 lib/libatk-1.0.so.0 lib/libatk-bridge-2.0.so.0 lib/libatspi.so.0
lib/libavcodec.so.62 lib/libavformat.so.62 lib/libavutil.so.60 lib/libblkid.so.1 lib/libbluray.so.3
lib/libbrotlicommon.so.1 lib/libbrotlidec.so.1 lib/libbrotlienc.so.1 lib/libbsd.so.0
lib/libbz2.so.1 lib/libcjson.so.1 lib/libcrypto.so.3 lib/libdav1d.so.7 lib/libdbus-1.so.3
lib/libdrm.so.2 lib/libdrm_amdgpu.so.1 lib/libdrm_intel.so.1 lib/libdvdcss.so.2 lib/libdvdnav.so.4
lib/libdvdread.so.8 lib/libeconf.so.0 lib/libelf.so.1 lib/libexpat.so.1 lib/libffi.so.8
lib/libfreebl3.so lib/libfreeblpriv3.so lib/libgallium-26.1.6.so lib/libgbm.so.1 lib/libgcc_s.so.1
lib/libgio-2.0.so.0 lib/libglib-2.0.so.0 lib/libgmodule-2.0.so.0 lib/libgobject-2.0.so.0
lib/libgomp.so.1 lib/libhwy.so.1 lib/libintl.so.8 lib/libjxl.so.0.11 lib/libjxl_cms.so.0.11
lib/libjxl_threads.so.0.11 lib/liblcms2.so.2 lib/liblzma.so.5 lib/libmbedcrypto.so.16
lib/libmd.so.0 lib/libmount.so.1 lib/libmp3lame.so.0 lib/libmpg123.so.0 lib/libnspr4.so
lib/libnss3.so lib/libnssckbi.so lib/libnssutil3.so lib/libnuma.so.1 lib/libogg.so.0
lib/libopenmpt.so.0 lib/libopus.so.0 lib/libpciaccess.so.0 lib/libpcre2-8.so.0 lib/libplc4.so
lib/libplds4.so lib/librav1e.so.0.8 lib/librist.so.4 lib/libsharpyuv.so.0 lib/libsmime3.so
lib/libsodium.so.26 lib/libsoftokn3.so lib/libsoxr.so.0 lib/libsqlite3.so.0 lib/libsrt.so.1.5
lib/libssh.so.4 lib/libssl.so.3 lib/libstdc++.so.6 lib/libswresample.so.6 lib/libtheoradec.so.2
lib/libtheoraenc.so.2 lib/libudev.so.1 lib/libudfread.so.3 lib/libva-drm.so.2 lib/libva-x11.so.2
lib/libva.so.2 lib/libvdpau.so.1 lib/libvorbis.so.0 lib/libvorbisenc.so.2 lib/libvorbisfile.so.3
lib/libvpl.so.2 lib/libvpx.so.11 lib/libwayland-client.so.0 lib/libwayland-egl.so.1
lib/libwebp.so.7 lib/libwebpmux.so.3 lib/libx264.so.164 lib/libx265.so.215 lib/libxcb-dri3.so.0
lib/libxcb-present.so.0 lib/libxcb-randr.so.0 lib/libxcb-shm.so.0 lib/libxcb-sync.so.1
lib/libxcb-xfixes.so.0 lib/libxcb.so.1 lib/libxkbcommon.so.0 lib/libxml2.so.2 lib/libxshmfence.so.1
lib/libxvidcore.so.4 lib/libz.so.1 lib/libzmq.so.5 lib/libzstd.so.1 libEGL.so libGLESv2.so
libVkICD_mock_icd.so libVkLayer_khronos_validation.so libvk_swiftshader.so libvulkan.so.1
""".words()

## Installed package file tree.
export let filetree = [
  {path: p"etc/ld-musl-x86_64.path", kind: "file"},
  {path: p"usr/bin/helium", kind: "file"},
  @[{path: fp"usr/lib/helium/{library}", kind: "binary"} for library in elf_paths],
  {path: p"usr/lib/helium", kind: "tree"},
]

const launcher = """#!/bin/xsh
let root = "/usr/lib/helium"
let inherited = e"LD_LIBRARY_PATH" ?? ""
let library_path = if inherited == "" {
  f"{root}/lib"
} else {
  f"{root}/lib:{inherited}"
}
unix.exec(
  process.command_argv(
    f"{root}/helium",
    ["helium", @args],
    env: {
      LD_LIBRARY_PATH: library_path,
      FONTCONFIG_FILE: f"{root}/fontconfig/helium.conf",
      FONTCONFIG_PATH: f"{root}/fontconfig",
    },
  ),
)?
"""

const fontconfig = """<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <dir>/usr/lib/helium/fonts</dir>
  <dir>/usr/share/fonts</dir>
  <cachedir prefix="xdg">fontconfig</cachedir>
  <include ignore_missing="yes">/usr/lib/helium/fontconfig/conf.d</include>
</fontconfig>
"""

## Package recipe export.
export proc build(dest: Path) [fs, error] {
  let release = path.absolute(p"helium")?

  guard release.is_dir() else {
    return Err(types.PmError.PackageContract("helium: release archive did not extract"))
  }

  let root = fp"{dest}/usr/lib/helium"
  root.mkdir(parents: true)

  for entry in fs.walk(release, gitignore: false)? |> sort-by .path {
    continue when entry.path == release

    let relative = entry.path.relative_to(release)
    let output = fp"{root}/{relative}"

    if entry.kind == "dir" {
      output.mkdir(parents: true)
    } else if entry.kind == "file" {
      let mode = if relative.display() == "chrome_sandbox" {
        0o4755
      } else if entry.path.executable() {
        0o755
      } else {
        0o644
      }
      fs.install(entry.path, output, mode, parents: true, overwrite: true)
    } else {
      return Err(types.PmError.PackageContract(f"helium: unsupported release entry {relative}"))
    }
  }

  fp"{dest}/usr/bin".mkdir()
  fp"{dest}/etc".mkdir()
  fp"{root}/fontconfig/helium.conf".write(fontconfig, mode: 0o644)
  fp"{dest}/usr/bin/helium".write(launcher, mode: 0o755)
  fp"{dest}/etc/ld-musl-x86_64.path".write(
    "/lib:/usr/local/lib:/usr/lib:/usr/lib/helium/lib\n",
    mode: 0o644,
  )
}
