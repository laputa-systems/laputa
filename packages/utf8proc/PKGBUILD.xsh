##! Package recipe metadata and build operations.
use pm.native_build
use pm.util as pm_util
use vmlib.c_build as make

## Package recipe export.
export const name = "utf8proc"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "2.12.0"

## Package recipe export.
export const rel = "2"

## Package recipe export.
export const deps = ["musl"]

## Package recipe export.
export const mkdeps_host = ["llvm-toolchain"]

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://github.com/JuliaStrings/utf8proc/archive/vVERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "f564011d38b2888d583d510b08e69ffa15aa117155db1b9b49ef1dfe1fa25111",
      },
    ],
  },
  {
    source: p"repository/pm/native_build.xsh => laputa-native-build.xsh",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
]

## Package recipe export.
export const filetree = [
  {
    path: p"usr/include/utf8proc.h",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/utf8proc/utf8proc-config-version.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/utf8proc/utf8proc-config.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/utf8proc/utf8proc-targets-release.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/utf8proc/utf8proc-targets.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/libutf8proc.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libutf8proc.so.3",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libutf8proc.so.3.3.0",
    kind: "binary",
  },
  {
    path: p"usr/lib/pkgconfig/libutf8proc.pc",
    kind: "file",
  },
]

# SDK consumers expect the upstream Release target and major-version constraint.
proc install_cmake_package(dest: Path) {
  let dir = fp"{dest}/usr/lib/cmake/utf8proc"
  dir.mkdir(true)
  fp"{dir}/utf8proc-config.cmake".write(
    r"""get_filename_component(PACKAGE_PREFIX_DIR "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
get_filename_component(_utf8proc_here "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
get_filename_component(_utf8proc_system "/usr/lib/cmake/utf8proc" REALPATH)
if(_utf8proc_here STREQUAL _utf8proc_system)
  set(PACKAGE_PREFIX_DIR "/usr")
endif()
unset(_utf8proc_here)
unset(_utf8proc_system)
include("${CMAKE_CURRENT_LIST_DIR}/utf8proc-targets.cmake")
foreach(component IN LISTS utf8proc_FIND_COMPONENTS)
  if(utf8proc_FIND_REQUIRED_${component} AND NOT utf8proc_${component}_FOUND)
    set(utf8proc_FOUND FALSE)
  endif()
endforeach()
""",
  )
  fp"{dir}/utf8proc-targets.cmake".write(
    r"""if(TARGET utf8proc::utf8proc)
  return()
endif()
get_filename_component(_utf8proc_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
get_filename_component(_utf8proc_here "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
get_filename_component(_utf8proc_system "/usr/lib/cmake/utf8proc" REALPATH)
if(_utf8proc_here STREQUAL _utf8proc_system)
  set(_utf8proc_prefix "/usr")
endif()
unset(_utf8proc_here)
unset(_utf8proc_system)
add_library(utf8proc::utf8proc SHARED IMPORTED)
set_target_properties(utf8proc::utf8proc PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES "${_utf8proc_prefix}/include")
include("${CMAKE_CURRENT_LIST_DIR}/utf8proc-targets-release.cmake")
unset(_utf8proc_prefix)
""",
  )
  fp"{dir}/utf8proc-targets-release.cmake".write(
    r"""set_property(TARGET utf8proc::utf8proc APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
set_target_properties(utf8proc::utf8proc PROPERTIES
  IMPORTED_LOCATION_RELEASE "${_utf8proc_prefix}/lib/libutf8proc.so.3.3.0"
  IMPORTED_SONAME_RELEASE "libutf8proc.so.3")
if(NOT EXISTS "${_utf8proc_prefix}/lib/libutf8proc.so.3.3.0")
  message(FATAL_ERROR "utf8proc imported library is missing")
endif()
""",
  )
  native_build.install_version(fp"{dir}/utf8proc-config-version.cmake", ver, .SameMajor)
}

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  # utf8proc.c includes utf8proc_data.c directly.
  let library = make.c_shared_library({
    cc,
    triple,
    cflags: ["-O3", "-DNDEBUG"],
    defs: ["-DUTF8PROC_EXPORTS", "-Dutf8proc_EXPORTS"],
    includes: ["-I."],
    root: p".",
    sources: [p"utf8proc.c"],
    out_dir: p"build",
    out: p"build/libutf8proc.so.3.3.0",
    soname: "libutf8proc.so.3",
    ldflags: ["-O3", "-DNDEBUG"],
    deps: [],
  })
  make.run_tasks(library.tasks, make.jobs()?)

  fs.install(library.output, fp"{dest}/usr/lib/libutf8proc.so.3.3.0", 0o755, parents: true, overwrite: true)
  fp"{dest}/usr/lib/libutf8proc.so.3".symlink(to: p"libutf8proc.so.3.3.0")
  fp"{dest}/usr/lib/libutf8proc.so".symlink(to: p"libutf8proc.so.3")
  fs.install(p"utf8proc.h", fp"{dest}/usr/include/utf8proc.h", 0o644, parents: true, overwrite: true)
  fp"{dest}/usr/lib/pkgconfig".mkdir(true)
  let pc = p"libutf8proc.pc.cmakein".read_text()?
    .replace("@CMAKE_INSTALL_PREFIX@", with: "/usr")
    .replace("@CMAKE_INSTALL_FULL_BINDIR@", with: "/usr/bin")
    .replace("@CMAKE_INSTALL_FULL_LIBDIR@", with: "/usr/lib")
    .replace("@CMAKE_INSTALL_FULL_INCLUDEDIR@", with: "/usr/include")
    .replace("@PROJECT_VERSION@", with: ver)
  fp"{dest}/usr/lib/pkgconfig/libutf8proc.pc".write(pc)
  install_cmake_package(dest)
}
