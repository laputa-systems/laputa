##! Shared FreeType package.
use pm.env as pm_env
use pm.native_build
use pm.util as pm_util
use vmlib.c_build as make

## Package name.
export const name = "freetype"
## Package kind.
export const package_kind = "payload"
## Upstream version.
export const ver = "2.15.0"
## Package revision.
export const rel = "4"
## Runtime dependencies.
export const deps = ["musl", "zlib", "libpng"]
## Build dependencies.
export const mkdeps_host = ["llvm-toolchain"]
## Verified source archive.
export const upstream_sources = [
  {
    source: p"https://download.savannah.gnu.org/releases/freetype/freetype-VERSION.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"}],
  },
  {
    source: p"repository/pm/native_build.xsh => laputa-native-build.xsh",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
]
## Installed files.
export const filetree = [
  {path: p"usr/include/freetype2", kind: "tree"},
  {path: p"usr/lib/cmake/freetype", kind: "tree"},
  {path: p"usr/lib/libfreetype.so", kind: "symlink"},
  {path: p"usr/lib/libfreetype.so.6", kind: "symlink"},
  {path: p"usr/lib/libfreetype.so.6.20.7", kind: "binary"},
  {path: p"usr/lib/pkgconfig/freetype2.pc", kind: "file"},
]

# Disabled drivers still expose ABI entry points. Only registration is reduced.
const sources = [
  p"src/autofit/autofit.c", p"src/base/ftbase.c", p"src/base/ftbbox.c",
  p"src/base/ftbdf.c", p"src/base/ftbitmap.c", p"src/base/ftcid.c",
  p"src/base/ftfstype.c", p"src/base/ftgasp.c", p"src/base/ftglyph.c",
  p"src/base/ftgxval.c", p"src/base/ftinit.c", p"src/base/ftmm.c",
  p"src/base/ftotval.c", p"src/base/ftpatent.c", p"src/base/ftpfr.c",
  p"src/base/ftstroke.c", p"src/base/ftsynth.c", p"src/base/fttype1.c",
  p"src/base/ftwinfnt.c", p"src/bdf/bdf.c", p"src/bzip2/ftbzip2.c",
  p"src/cache/ftcache.c", p"src/cff/cff.c", p"src/cid/type1cid.c",
  p"src/gzip/ftgzip.c", p"src/hvf/hvf.c", p"src/lzw/ftlzw.c",
  p"src/pcf/pcf.c", p"src/pfr/pfr.c", p"src/psaux/psaux.c",
  p"src/pshinter/pshinter.c", p"src/psnames/psnames.c", p"src/raster/raster.c",
  p"src/sdf/sdf.c", p"src/sfnt/sfnt.c", p"src/smooth/smooth.c",
  p"src/svg/svg.c", p"src/truetype/truetype.c", p"src/type1/type1.c",
  p"src/type42/type42.c", p"src/winfonts/winfnt.c", p"builds/unix/ftsystem.c",
  p"src/base/ftdebug.c",
]

# Config-mode consumers use both targets and same-major version selection.
proc install_cmake_interface(dest: Path) {
  let dir = fp"{dest}/usr/lib/cmake/freetype"
  dir.mkdir(true)
  fp"{dir}/freetype-config.cmake".write(r"""# FreeType imported targets, relative to the installed prefix.
if(TARGET freetype AND TARGET Freetype::Freetype)
  return()
endif()
if(TARGET freetype OR TARGET Freetype::Freetype)
  message(FATAL_ERROR "FreeType targets are only partially defined")
endif()
get_filename_component(_freetype_prefix "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
get_filename_component(_freetype_prefix "${_freetype_prefix}/../../.." ABSOLUTE)
add_library(freetype SHARED IMPORTED)
set_target_properties(freetype PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES "${_freetype_prefix}/include/freetype2")
add_library(Freetype::Freetype INTERFACE IMPORTED)
set_target_properties(Freetype::Freetype PROPERTIES INTERFACE_LINK_LIBRARIES freetype)
include("${CMAKE_CURRENT_LIST_DIR}/freetype-config-release.cmake")
unset(_freetype_prefix)
""")
  fp"{dir}/freetype-config-release.cmake".write(r"""# FreeType Release shared library.
set_property(TARGET freetype APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
set_target_properties(freetype PROPERTIES
  IMPORTED_LOCATION_RELEASE "${_freetype_prefix}/lib/libfreetype.so.6.20.7"
  IMPORTED_SONAME_RELEASE "libfreetype.so.6")
if(NOT EXISTS "${_freetype_prefix}/lib/libfreetype.so.6.20.7")
  message(FATAL_ERROR "FreeType shared library is missing")
endif()
""")
  native_build.install_version(fp"{dir}/freetype-config-version.cmake", ver, .SameMajor)
}

## Build the shared library.
export proc build(dest: Path) [fs, process, env, error] {
  let modules = p"include/freetype/config/ftmodule.h"
  let text = modules.read_text()?
  modules.write(text
    .replace("FT_USE_MODULE( FT_Driver_ClassRec, t1_driver_class )\n", with: "")
    .replace("FT_USE_MODULE( FT_Driver_ClassRec, t1cid_driver_class )\n", with: "")
    .replace("FT_USE_MODULE( FT_Driver_ClassRec, pfr_driver_class )\n", with: "")
    .replace("FT_USE_MODULE( FT_Driver_ClassRec, t42_driver_class )\n", with: "")
    .replace("FT_USE_MODULE( FT_Driver_ClassRec, winfnt_driver_class )\n", with: "")
    )
  let generated = p"build/include/freetype/config"
  generated.mkdir(true)
  let config = p"builds/unix/ftconfig.h.in".read_text()?
    .replace("#undef HAVE_UNISTD_H", with: "#define HAVE_UNISTD_H 1")
    .replace("#undef HAVE_FCNTL_H", with: "#define HAVE_FCNTL_H 1")
  fp"{generated}/ftconfig.h".write(config)
  let options = p"include/freetype/config/ftoption.h".read_text()?
    .replace("/* #define FT_CONFIG_OPTION_SYSTEM_ZLIB */", with: "#define FT_CONFIG_OPTION_SYSTEM_ZLIB")
    .replace("/* #define FT_CONFIG_OPTION_USE_PNG */", with: "#define FT_CONFIG_OPTION_USE_PNG")
  fp"{generated}/ftoption.h".write(options)

  let root = fs.cwd()?
  let sysroot = pm_env.target_root()
  let cc = process.which("cc")?
  let out = p"build/libfreetype.so.6.20.7"
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let compiled = make.compile_c_tasks(
    cc, triple, ["-O3", "-DNDEBUG", "-flto=thin", "-fPIC", "-fvisibility=hidden"],
    ["-DFT2_BUILD_LIBRARY", "-Dfreetype_EXPORTS"],
    ["-Ibuild/include", "-Iinclude", "-Ibuild/include/freetype/config", f"-I{sysroot}/usr/include/libpng16"],
    root, sources, p"build/objects",
  )
  let link = make.link_shared_task(
    cc, triple, compiled.objects, "libfreetype.so.6",
    ["-flto=thin", "-Wl,-z,relro,-z,now"], out, compiled.deps,
  )
  # Buildlib puts ldflags before objects. Append libraries after the objects so
  # --as-needed cannot discard them before their references are encountered.
  let linked = {...link, argv: link.argv.extend(["-lpng16", "-lz"])}
  make.run_tasks(compiled.tasks.push(linked), make.jobs()?)

  let inc = fp"{dest}/usr/include/freetype2"
  let include_root = fp"{root}/include"
  for entry in fs.walk(include_root, gitignore: false)? {
    let relpath = entry.path.relative_to(include_root)
    let reltext = relpath.display()
    continue when entry.kind != "file" or reltext.starts_with("freetype/internal/")
    continue when reltext == "freetype/config/ftconfig.h" or reltext == "freetype/config/ftoption.h"
    fs.install(entry.path, fp"{inc}/{relpath}", 0o644, parents: true, overwrite: true)
  }
  for header in ["ftconfig.h", "ftoption.h"] {
    fs.install(fp"{generated}/{header}", fp"{inc}/freetype/config/{header}", 0o644, parents: true, overwrite: true)
  }
  let libdir = fp"{dest}/usr/lib"
  fs.install(out, fp"{libdir}/libfreetype.so.6.20.7", 0o755, parents: true, overwrite: true)
  fp"{libdir}/libfreetype.so.6".symlink(to: p"libfreetype.so.6.20.7")
  fp"{libdir}/libfreetype.so".symlink(to: p"libfreetype.so.6")
  let pc = p"builds/unix/freetype2.in".read_text()?
    .replace("%prefix%", with: "/usr")
    .replace("%exec_prefix%", with: r"${prefix}")
    .replace("%libdir%", with: r"${prefix}/lib")
    .replace("%includedir%", with: r"${prefix}/include")
    .replace("%ft_version%", with: "26.7.20")
    .replace("%PKGCONFIG_REQUIRES%", with: "")
    .replace("%PKGCONFIG_REQUIRES_PRIVATE%", with: "zlib, libpng")
    .replace("%PKGCONFIG_LIBS%", with: r"-L${libdir} -lfreetype")
    .replace("%PKGCONFIG_LIBS_PRIVATE%", with: "")
  fp"{libdir}/pkgconfig".mkdir(true)
  fp"{libdir}/pkgconfig/freetype2.pc".write(pc)
  install_cmake_interface(dest)
}
