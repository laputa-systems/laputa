##! The Chromium musl desktop browser, installed from the checksum-pinned
##! chromium-build release archive. Graphics come from Laputa's Mesa.
use pm.types

## Package recipe export.
export const name = "chromium"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Upstream Chromium version.
export const ver = "156.0.8078.79"

## Package revision of the pinned release.
export const rel = "3"

## The released archive exists for x86_64 musl only.
export const architectures = ["x86_64"]

## The browser links libgbm.so.1, and ANGLE opens libEGL.so.1 and libGLESv2.so.2
## by name. All three must come from one Mesa, so the archive bundles none.
export const deps = ["musl", "mesa"]

## The launcher is XSH and ALSA reads its configuration tree.
export const runtime_only_deps = ["xsh", "alsa-lib"]

## Package recipe export.
export const mkdeps_host: List[Str] = []

## Preserve the released binaries without stripping.
export const nostrip = true

# The pinned release archive SHA-256.
const archive_sha256 = "042f303583493aba598a5be5fbff2cdbf9b0013f63a3a94a10a6a80acc7942dd"

let release = f"chromium-desktop-{ver}-r{rel}"

## Package recipe export.
export let upstream_sources = [
  {
    source: fp"https://github.com/laputa-systems/chromium-build/releases/download/{release}/{release}-linux-x86_64-musl.tar.xz => chromium",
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

# PM reads filetree when it loads the recipe, before the archive is fetched, and
# rejects an ELF output that is not declared as binary, so this list is static.
let elf_paths = """
chrome chrome_crashpad_handler chrome_sandbox
lib/libasound.so.2 lib/libexpat.so.1 lib/libffi.so.8 lib/libfreebl3.so lib/libfreeblpriv3.so
lib/libnspr4.so lib/libnss3.so lib/libnssckbi.so lib/libnssutil3.so lib/libplc4.so lib/libplds4.so
lib/libsmime3.so lib/libsoftokn3.so lib/libsqlite3.so.0 lib/libudev.so.1 lib/libxkbcommon.so.0
libEGL.so libGLESv2.so libVkICD_mock_icd.so libvk_swiftshader.so libvulkan.so.1
""".words()

## Installed package file tree.
export let filetree = [
  {path: p"usr/bin/chromium", kind: "file"},
  @[{path: fp"usr/lib/chromium/{library}", kind: "binary"} for library in elf_paths],
  {path: p"usr/lib/chromium", kind: "tree"},
  {path: p"usr/share/licenses/chromium", kind: "tree"},
]

# NOTICES.txt names the texts by their path below licenses/, so the three keep their places relative to each other.
const legal_entries = ["NOTICES.txt", "CORRESPONDING-SOURCE.txt", "licenses"]

const launcher = """#!/bin/xsh
let root = "/usr/lib/chromium"
unix.exec(
  process.command_argv(
    f"{root}/chrome",
    ["chromium", @args],
    env: {
      FONTCONFIG_FILE: f"{root}/fontconfig/laputa.conf",
      FONTCONFIG_PATH: f"{root}/fontconfig",
    },
  ),
)?
"""

const fontconfig = """<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <dir>/usr/lib/chromium/fonts</dir>
  <dir>/usr/share/fonts</dir>
  <cachedir prefix="xdg">fontconfig</cachedir>
  <include ignore_missing="yes">/usr/lib/chromium/fontconfig/conf.d</include>
</fontconfig>
"""

## Package recipe export.
export proc build(dest: Path) [fs, error] {
  let release = path.absolute(p"chromium")?

  guard release.is_dir() else {
    return Err(types.PmError.PackageContract("chromium: release archive did not extract"))
  }

  let root = fp"{dest}/usr/lib/chromium"
  let legal = fp"{dest}/usr/share/licenses/chromium"
  root.mkdir(parents: true)

  for entry in fs.walk(release, gitignore: false)? |> sort-by .path {
    continue when entry.path == release

    let relative = entry.path.relative_to(release)
    let output = if relative.display().split("/")[0] in legal_entries { fp"{legal}/{relative}" } else { fp"{root}/{relative}" }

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
      return Err(types.PmError.PackageContract(f"chromium: unsupported release entry {relative}"))
    }
  }

  fp"{dest}/usr/bin".mkdir()
  fp"{root}/fontconfig/laputa.conf".write(fontconfig, mode: 0o644)
  fp"{dest}/usr/bin/chromium".write(launcher, mode: 0o755)
}
