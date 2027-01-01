##! Shared PNG library package.
use pm.native_build
use pm.util as pm_util
use vmlib.c_build as make

## Package declaration.
export const name = "libpng"
## Package declaration.
export const package_kind = "payload"
## Package declaration.
export const ver = "1.6.59"
## Package declaration.
export const rel = "2"
## Package declaration.
export const deps = ["musl", "zlib"]
## Package declaration.
export const mkdeps_host = ["llvm-toolchain"]
## Package declaration.
export const upstream_sources = [
  {
    source: p"https://download.sourceforge.net/libpng/libpng-VERSION.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "d80dd2a38a37f803cb9b6ac7b14bd6e74ddc3b654780a8380bdf93523fdb4389"}],
  },
  {
    source: p"repository/pm/native_build.xsh => laputa-native-build.xsh",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
]
## Package declaration.
export const filetree = [
  {path: p"usr/include/libpng16", kind: "tree"},
  {path: p"usr/include/png.h", kind: "file"},
  {path: p"usr/include/pngconf.h", kind: "file"},
  {path: p"usr/include/pnglibconf.h", kind: "file"},
  {path: p"usr/lib/cmake/PNG", kind: "tree"},
  {path: p"usr/lib/libpng", kind: "tree"},
  {path: p"usr/lib/libpng.so", kind: "symlink"},
  {path: p"usr/lib/libpng16.so", kind: "symlink"},
  {path: p"usr/lib/libpng16.so.16", kind: "symlink"},
  {path: p"usr/lib/libpng16.so.16.59.0", kind: "binary"},
  {path: p"usr/lib/pkgconfig/libpng.pc", kind: "symlink"},
  {path: p"usr/lib/pkgconfig/libpng16.pc", kind: "file"},
  {path: p"usr/share/man/man3/libpng.3", kind: "file"},
  {path: p"usr/share/man/man3/libpngpf.3", kind: "file"},
  {path: p"usr/share/man/man5/png.5", kind: "file"},
]

# The release tarball includes the standard feature header. Bind it to the
# target zlib and let png.h select the exports for this configuration.
proc configure_api(cc: Path, triple: Str) {
  p"zver.c".write("#include <zlib.h>\nZLIB_VERNUM\n")
  let expanded = run.text $cc "-target" $triple "-E" "-P" "zver.c"
  let lines = expanded.trim().lines()
  let version = lines[-1].trim()
  guard rx"^0x[0-9a-fA-F]+$".matches(version) else { fail "unrecognized zlib version" }
  let template = p"scripts/pnglibconf.h.prebuilt".read_text()?
  let unknown = "#define PNG_ZLIB_VERNUM 0 /* unknown */"
  guard unknown in template else { fail "unrecognized pnglibconf.h" }
  p"pnglibconf.h".write(template.replace(unknown, with: f"#define PNG_ZLIB_VERNUM {version}"))

  p"exports.c".write(
    """#define PNG_EXPORTA(ordinal, type, name, args, attributes) PNG_API_ENTRY name
#include "png.h"
""",
  )
  let api = run.text $cc "-target" $triple "-E" "-P" "-I." "exports.c"
  let symbols = [line.trim().split(" ")[1].split(";")[0] for line in api.lines() if line.trim().starts_with("PNG_API_ENTRY ")]
  let expected = [
    line.trim().split(" ")[0] for line in p"scripts/symbols.def".read_lines()?
    if line.trim().starts_with("png_") and line.trim().split(" ")[0] not in ["png_err", "png_set_strip_error_numbers"]
  ]
  guard symbols.len() == 256 and (symbols |> sort) == (expected |> sort) else {
    let extra = [item for item in symbols if item not in expected]
    let missing = [item for item in expected if item not in symbols]
    fail f"libpng configured exports differ from the pinned symbol list ({symbols.len()} of {expected.len()}), extra {extra.join(" ")}, missing {missing.join(" ")}"
  }
  p"libpng.vers".write("PNG16_0 { global:\n" + symbols.join(";\n") + ";\nlocal: *; };\n")
}

proc install_metadata(dest: Path) {
  let libdir = fp"{dest}/usr/lib"
  let pc = p"libpng.pc.in".read_text()?
    .replace("@prefix@", with: "/usr")
    .replace("@exec_prefix@", with: "/usr")
    .replace("@libdir@", with: "/usr/lib")
    .replace("@includedir@", with: "/usr/include")
    .replace("@PNGLIB_VERSION@", with: ver)
    .replace("@PNGLIB_MAJOR@", with: "1")
    .replace("@PNGLIB_MINOR@", with: "6")
    .replace("@LIBS@", with: "-lz -lm")
  fp"{libdir}/pkgconfig".mkdir()
  fp"{libdir}/pkgconfig/libpng16.pc".write(pc)
  fp"{libdir}/pkgconfig/libpng.pc".symlink(to: p"libpng16.pc")

  let dir = fp"{libdir}/cmake/PNG"
  dir.mkdir()
  fp"{dir}/PNGConfig.cmake".write(
    r"""include(CMakeFindDependencyMacro)
find_dependency(ZLIB REQUIRED)
include("${CMAKE_CURRENT_LIST_DIR}/PNGTargets.cmake")
if(NOT TARGET PNG::PNG)
  add_library(PNG::PNG INTERFACE IMPORTED)
  target_link_libraries(PNG::PNG INTERFACE PNG::png_shared)
endif()
""",
  )
  native_build.install_version(fp"{dir}/PNGConfigVersion.cmake", ver, .SameMinor)
  for modern in [true, false] {
    let base = if modern { fp"{dir}/PNGTargets" } else { fp"{libdir}/libpng/libpng16" }
    let target = if modern { "PNG::png_shared" } else { "png_shared" }
    let up = if modern { "../../.." } else { "../.." }
    base.parent().mkdir()
    fp"{base}.cmake".write(
      r"""if(NOT TARGET @target@)
  get_filename_component(_png_prefix "${CMAKE_CURRENT_LIST_DIR}/@up@" ABSOLUTE)
  add_library(@target@ SHARED IMPORTED)
  set_target_properties(@target@ PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${_png_prefix}/include/libpng16"
    INTERFACE_SYSTEM_INCLUDE_DIRECTORIES "${_png_prefix}/include/libpng16"
    INTERFACE_LINK_LIBRARIES "ZLIB::ZLIB;m")
  include("${CMAKE_CURRENT_LIST_DIR}/@base@-release.cmake")
  unset(_png_prefix)
endif()
""".replace("@target@", with: target).replace("@up@", with: up).replace("@base@", with: base.name()),
    )
    fp"{base}-release.cmake".write(
      r"""set_target_properties(@target@ PROPERTIES
  IMPORTED_CONFIGURATIONS RELEASE
  IMPORTED_LOCATION_RELEASE "${_png_prefix}/lib/libpng16.so.16.59.0"
  IMPORTED_SONAME_RELEASE "libpng16.so.16")
""".replace("@target@", with: target),
    )
  }
}

## Compile the platform-specific filters selected by upstream for Linux.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let arch = pm_util.target_arch()?
  let triple = f"{arch}-linux-musl"
  configure_api(cc, triple)
  let filters = match arch {
    "x86_64" => [p"intel/intel_init.c", p"intel/filter_sse2_intrinsics.c"]
    "aarch64" => [p"arm/arm_init.c", p"arm/filter_neon_intrinsics.c", p"arm/palette_neon_intrinsics.c"]
    else => { fail f"unsupported libpng target {arch}" }
  }
  let enabled = if arch == "x86_64" { "-DPNG_INTEL_SSE_OPT=1" } else { "-DPNG_ARM_NEON_OPT=2" }
  let sources = [
    p"png.c", p"pngerror.c", p"pngget.c", p"pngmem.c", p"pngpread.c", p"pngread.c", p"pngrio.c",
    p"pngrtran.c", p"pngrutil.c", p"pngset.c", p"pngtrans.c", p"pngwio.c", p"pngwrite.c",
    p"pngwtran.c", p"pngwutil.c", @filters,
  ]
  let compiled = make.compile_c_tasks(
    cc, triple, ["-O3", "-DNDEBUG", "-fPIC"], [enabled, "-Dpng_shared_EXPORTS"], ["-I."], p".", sources, p"obj",
  )
  let out = p"obj/libpng16.so.16.59.0"
  let map = p"libpng.vers"
  let cmd = make.link_shared_task(cc, triple, compiled.objects, "libpng16.so.16", [], out, compiled.deps)
  let link = {
    ...cmd,
    inputs: cmd.inputs.push(map),
    argv: [cc, "-target", triple, "-shared", "-Wl,-soname,libpng16.so.16", "-Wl,--version-script,libpng.vers",
      @compiled.objects, "-lz", "-lm", "-o", out],
  }
  make.run_tasks(compiled.tasks.push(link), make.jobs()?)
  let libdir = fp"{dest}/usr/lib"
  fs.install(out, fp"{libdir}/{out.name()}", 0o755)
  fp"{libdir}/libpng16.so.16".symlink(to: fp"{out.name()}")
  fp"{libdir}/libpng16.so".symlink(to: p"libpng16.so.16")
  fp"{libdir}/libpng.so".symlink(to: p"libpng16.so")
  for header in [p"png.h", p"pngconf.h", p"pnglibconf.h"] {
    fs.install(header, fp"{dest}/usr/include/libpng16/{header}", 0o644)
    fs.install(header, fp"{dest}/usr/include/{header}", 0o644)
  }
  for man in [p"libpng.3", p"libpngpf.3", p"png.5"] {
    let section = if man == p"png.5" { "5" } else { "3" }
    fs.install(man, fp"{dest}/usr/share/man/man{section}/{man}", 0o644)
  }
  fp"{dest}/usr/bin".mkdir()
  install_metadata(dest)
}
