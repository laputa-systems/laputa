##! Shared HarfBuzz package.
use pm.env as pm_env
use pm.target as pm_target
use pm.types
use pm.util as pm_util
use vmlib.c_build as make

## Package name.
export const name = "harfbuzz"
## Package kind.
export const package_kind = "payload"
## Upstream version.
export const ver = "15.0.0"
## Package revision.
export const rel = "2"
## Runtime dependencies.
export const deps = ["musl", "freetype"]
## Build dependencies.
export const mkdeps_host = ["llvm-toolchain", "pkgconf"]
## Verified source archive.
export const upstream_sources = [
  {
    source: p"https://github.com/harfbuzz/harfbuzz/releases/download/VERSION/harfbuzz-VERSION.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "968536e9abd782f07f7954044c0c4020199fcdd39b41d221ec42d2a3be4a44df"}],
  },
]
## Installed files.
export const filetree = [
  {path: p"usr/include/harfbuzz", kind: "tree"},
  {path: p"usr/lib/libharfbuzz.so", kind: "symlink"},
  {path: p"usr/lib/libharfbuzz.so.0", kind: "symlink"},
  {path: p"usr/lib/libharfbuzz.so.0.61500.0", kind: "binary"},
  {path: p"usr/lib/pkgconfig/harfbuzz.pc", kind: "file"},
]
# The upstream build compiles the includes as separate translation units.
const source_include = rx"""^#include "([A-Za-z0-9_./-]+\.cc)"$"""

const headers = [
  "hb-aat-layout.h", "hb-aat.h", "hb-blob.h", "hb-buffer.h", "hb-common.h",
  "hb-cplusplus.hh", "hb-deprecated.h", "hb-draw.h", "hb-face.h", "hb-font.h",
  "hb-ft.h", "hb-map.h", "hb-ot-color.h", "hb-ot-deprecated.h", "hb-ot-fetch.h",
  "hb-ot-font.h", "hb-ot-layout.h", "hb-ot-math.h", "hb-ot-meta.h", "hb-ot-metrics.h",
  "hb-ot-name.h", "hb-ot-shape.h", "hb-ot-var.h", "hb-ot.h", "hb-paint.h",
  "hb-script-list.h", "hb-set.h", "hb-shape-plan.h", "hb-shape.h", "hb-style.h",
  "hb-unicode.h", "hb-version.h", "hb.h",
]

const features = [
  "CAIRO", "CORETEXT", "DIRECTWRITE", "FREETYPE", "GDI", "GLIB", "GOBJECT",
  "GRAPHITE", "GPU", "ICU", "RASTER", "SUBSET", "UNISCRIBE", "VECTOR", "WASM",
]

proc source_files() {
  let sources: List[Path] = collect {
    for line in p"src/harfbuzz.cc".lines()? {
      if let [_, file] = source_include.captures(line) {
        yield fp"src/{file}"
      } else {
        return Err(types.PmError.PackageContract("harfbuzz: unexpected amalgamation source line"))
      }
    }
  }
  if sources.len() != 69 {
    return Err(types.PmError.PackageContract("harfbuzz: unexpected amalgamation source count"))
  }
  sources
}

proc install_headers(dest: Path) {
  for header in headers {
    fs.install(fp"src/{header}", fp"{dest}/usr/include/harfbuzz/{header}", 0o644, parents: true, overwrite: true)
  }
  var text = p"src/hb-features.h.in".read_text()?
  for feature in features {
    let marker = f"#mesondefine HB_HAS_{feature}"
    if text.split(marker).len() != 2 {
      return Err(types.PmError.PackageContract(f"harfbuzz: missing or duplicate feature {feature}"))
    }
    let replacement = if feature == "FREETYPE" { f"#define HB_HAS_{feature} 1" } else { f"/* #undef HB_HAS_{feature} */" }
    text = text.replace(marker, with: replacement)
  }
  if "#mesondefine" in text {
    return Err(types.PmError.PackageContract("harfbuzz: unexpected feature"))
  }
  fp"{dest}/usr/include/harfbuzz/hb-features.h".write(text)
}

proc pkgconfig_text() {
  p"src/harfbuzz.pc.in".read_text()?
    .replace("%prefix%", with: "/usr")
    .replace("%exec_prefix%", with: r"${prefix}")
    .replace("%libdir%", with: r"${prefix}/lib")
    .replace("%includedir%", with: r"${prefix}/include")
    .replace("%VERSION%", with: ver)
    .replace("%libs_private%", with: "-pthread")
    .replace("%requires_private%", with: "freetype2 >= 20.0.14")
}

## Build the shared library.
export proc build(dest: Path) [fs, process, env, error] {
  let _ = pm_target.recipe_target()?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let cxx = process.which("c++")?
  let cc = process.which("cc")?
  let pc = make.pkg_config_flags(pm_env.pkg_config_context()?, ["freetype2"])?
  let {cflags: pc_cflags, libs: pc_libs, ..} = pc
  let compiled = make.compile_lo_tasks(
    cxx, triple,
    ["-Oz", "-DNDEBUG", "-DHB_MINI", "-std=gnu++11", "-flto=thin", "-fvisibility-inlines-hidden", "-fno-rtti", "-fno-exceptions", "-fno-threadsafe-statics"],
    ["-DHAVE_ATEXIT", "-DHAVE_MPROTECT", "-DHAVE_SYSCONF", "-DHAVE_GETPAGESIZE", "-DHAVE_MMAP", "-DHAVE_ISATTY", "-DHAVE_UNISTD_H", "-DHAVE_SYS_MMAN_H", "-DHAVE_STDBOOL_H", "-DHAVE_PTHREAD", "-DHAVE_FREETYPE=1", "-DHAVE_FT_GET_VAR_BLEND_COORDINATES", "-DHAVE_FT_SET_VAR_BLEND_COORDINATES", "-DHAVE_FT_DONE_MM_VAR", "-DHAVE_FT_GET_TRANSFORM"],
    ["-Isrc", @pc_cflags], p".", source_files()?, p"obj",
  )
  let output = p"obj/libharfbuzz.so.0.61500.0"
  let base_link = make.link_shared_task(cc, triple, compiled.objects, "libharfbuzz.so.0", [], output, compiled.deps)
  # Dependencies follow the objects, so --as-needed does not discard FreeType.
  let objects = compiled.objects
  let link = {...base_link, argv: [cc, "-target", triple, "-shared", "-Wl,-soname,libharfbuzz.so.0", "-flto=thin", @objects, @pc_libs, "-lm", "-o", output]}
  make.run_tasks(compiled.tasks.push(link), make.jobs()?)
  fs.install(output, fp"{dest}/usr/lib/libharfbuzz.so.0.61500.0", 0o755, parents: true, overwrite: true)
  fp"{dest}/usr/lib/libharfbuzz.so.0".symlink(to: p"libharfbuzz.so.0.61500.0")
  fp"{dest}/usr/lib/libharfbuzz.so".symlink(to: p"libharfbuzz.so.0")
  install_headers(dest)
  fp"{dest}/usr/lib/cmake".mkdir()
  fp"{dest}/usr/lib/pkgconfig".mkdir(true)
  fp"{dest}/usr/lib/pkgconfig/harfbuzz.pc".write(pkgconfig_text()?)
}
