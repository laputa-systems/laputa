##! XSH module `PKGBUILD` package and build operations.
use pm.util as pm_util
use vmlib.c_build as make

## Exported declaration `name`.
export const name = "expat"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "2.11.0"

## Exported declaration `rel`.
export const rel = "1"

## Exported declaration `deps`.
export const deps = ["musl"]

## Exported declaration `mkdeps_host`.
export const mkdeps_host = ["llvm-toolchain"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"https://github.com/libexpat/libexpat/releases/download/R_2_11_0/expat-VERSION.tar.xz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "61e7614b602201c28a189dafee78f5bceaee192bbde46a930752ff09cf5542fa",
      },
    ],
  },
]

## Exported declaration `filetree`.
export const filetree = [
  {
    path: p"usr/include/expat.h",
    kind: "file",
  },
  {
    path: p"usr/include/expat_config.h",
    kind: "file",
  },
  {
    path: p"usr/include/expat_external.h",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/expat-2.11.0/expat-config-version.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/expat-2.11.0/expat-config.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/expat-2.11.0/expat-release.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/expat-2.11.0/expat.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/libexpat.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libexpat.so.1",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libexpat.so.1.14.0",
    kind: "binary",
  },
  {
    path: p"usr/lib/pkgconfig/expat.pc",
    kind: "file",
  },
  {
    path: p"usr/share/doc/expat/AUTHORS",
    kind: "file",
  },
  {
    path: p"usr/share/doc/expat/changelog",
    kind: "file",
  },
]

# Configure the upstream template for the two little-endian Linux musl targets.
# These are the feature detections in the original CMake-built payload.
proc configure_header() {
  var config = p"expat_config.h.cmake".read_text()?
  for macro_name in [
    "HAVE_DLFCN_H", "HAVE_FCNTL_H", "HAVE_GETRANDOM", "HAVE_GETENTROPY",
    "HAVE_INTTYPES_H", "HAVE_MEMORY_H", "HAVE_MMAP", "HAVE_STDINT_H",
    "HAVE_STDLIB_H", "HAVE_STRINGS_H", "HAVE_STRING_H", "HAVE_SYSCALL_GETRANDOM",
    "HAVE_SYS_STAT_H", "HAVE_SYS_TYPES_H", "HAVE_UNISTD_H", "STDC_HEADERS", "XML_DTD", "XML_NS",
  ] {
    config = config.replace(f"#cmakedefine {macro_name}\n", with: f"#define {macro_name}\n")
  }

  for macro_name in ["HAVE_ARC4RANDOM", "HAVE_ARC4RANDOM_BUF", "HAVE_GETPAGESIZE", "WORDS_BIGENDIAN", "XML_DEV_URANDOM"] {
    config = config.replace(f"#cmakedefine {macro_name}\n", with: f"/* #undef {macro_name} */\n")
  }

  config = config.replace("#cmakedefine BYTEORDER @BYTEORDER@", with: "#define BYTEORDER 1234")
    .replace("#cmakedefine off_t @off_t@", with: "/* #undef off_t */")
    .replace("@PACKAGE_NAME@", with: "expat")
    .replace("@PACKAGE_BUGREPORT@", with: "https://github.com/libexpat/libexpat/issues")
    .replace("@PACKAGE_STRING@", with: f"expat {ver}")
    .replace("@PACKAGE_TARNAME@", with: "expat")
    .replace("@PACKAGE_VERSION@", with: ver)
    .replace("@XML_CONTEXT_BYTES@", with: "1024")
    .replace("@XML_GE@", with: "1")

  for macro_name in ["PACKAGE_BUGREPORT", "PACKAGE_NAME", "PACKAGE_STRING", "PACKAGE_TARNAME", "PACKAGE_VERSION"] {
    config = config.replace(f"#cmakedefine {macro_name} ", with: f"#define {macro_name} ")
  }

  if "#cmakedefine" in config or "@" in config {
    fail "unexpanded expat configuration template"
  }
  let output = p"expat_config.h"
  if ! output.exists() or output.read_text()? != config {
    output.write(config)
  }
}

# Minimal relocatable CMake consumer interface, not a CMake build graph.
# Keep the upstream target and component names while downstreams use them.
proc install_cmake_metadata(dest: Path) {
  let dir = fp"{dest}/usr/lib/cmake/expat-{ver}"
  dir.mkdir(true)
  fp"{dir}/expat-config.cmake".write(
    r"""include("${CMAKE_CURRENT_LIST_DIR}/expat.cmake")
set(expat_attr_info_FOUND OFF)
set(expat_dtd_FOUND ON)
set(expat_large_size_FOUND OFF)
set(expat_min_size_FOUND OFF)
set(expat_ns_FOUND ON)
set(expat_context_bytes_FOUND ON)
set(expat_char_FOUND ON)
set(expat_ushort_FOUND OFF)
set(expat_wchar_t_FOUND OFF)
foreach(_component IN LISTS expat_FIND_COMPONENTS)
  if(NOT expat_${_component}_FOUND AND expat_FIND_REQUIRED_${_component})
    set(expat_FOUND FALSE)
  endif()
endforeach()
unset(_component)
""",
  )
  fp"{dir}/expat.cmake".write(
    r"""if(NOT TARGET expat::expat)
  get_filename_component(_expat_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
  get_filename_component(_expat_current "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
  get_filename_component(_expat_original "/usr/lib/cmake/expat-2.11.0" REALPATH)
  if(_expat_current STREQUAL _expat_original)
    set(_expat_prefix "/usr")
  endif()
  unset(_expat_current)
  unset(_expat_original)
  if(NOT EXISTS "${_expat_prefix}/lib/libexpat.so.1.14.0")
    message(FATAL_ERROR "The expat::expat imported library is missing")
  endif()
  add_library(expat::expat SHARED IMPORTED)
  set_target_properties(expat::expat PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${_expat_prefix}/include"
    INTERFACE_LINK_LIBRARIES "m")
  include("${CMAKE_CURRENT_LIST_DIR}/expat-release.cmake")
  unset(_expat_prefix)
endif()
""",
  )
  fp"{dir}/expat-release.cmake".write(
    r"""set_property(TARGET expat::expat APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
set_target_properties(expat::expat PROPERTIES
  IMPORTED_LOCATION_RELEASE "${_expat_prefix}/lib/libexpat.so.1.14.0"
  IMPORTED_SONAME_RELEASE "libexpat.so.1")
""",
  )
  fp"{dir}/expat-config-version.cmake".write(
    r"""set(PACKAGE_VERSION "2.11.0")
set(PACKAGE_VERSION_COMPATIBLE FALSE)
if(NOT PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  if(PACKAGE_FIND_VERSION_RANGE)
    if(PACKAGE_FIND_VERSION_MIN_MAJOR STREQUAL "2" AND
       ((PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "INCLUDE" AND PACKAGE_FIND_VERSION_MAX_MAJOR STREQUAL "2" AND PACKAGE_VERSION VERSION_LESS_EQUAL PACKAGE_FIND_VERSION_MAX) OR
        (PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "EXCLUDE" AND PACKAGE_FIND_VERSION_MAX VERSION_LESS_EQUAL "3" AND PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION_MAX)))
      set(PACKAGE_VERSION_COMPATIBLE TRUE)
    endif()
  elseif(PACKAGE_FIND_VERSION_MAJOR STREQUAL "2")
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
    if(PACKAGE_FIND_VERSION STREQUAL PACKAGE_VERSION)
      set(PACKAGE_VERSION_EXACT TRUE)
    endif()
  endif()
endif()
if(DEFINED CMAKE_SIZEOF_VOID_P AND NOT CMAKE_SIZEOF_VOID_P STREQUAL "" AND NOT CMAKE_SIZEOF_VOID_P STREQUAL "8")
  set(PACKAGE_VERSION "${PACKAGE_VERSION} (64bit)")
  set(PACKAGE_VERSION_UNSUITABLE TRUE)
endif()
""",
  )
}

proc install_pc(libdir: Path) {
  let pc = p"expat.pc.in".read_text()?.replace("@prefix@", with: "/usr")
    .replace("@exec_prefix@", with: r"${prefix}")
    .replace("@libdir@", with: r"${exec_prefix}/lib")
    .replace("@includedir@", with: r"${prefix}/include")
    .replace("@PACKAGE_NAME@", with: name)
    .replace("@PACKAGE_VERSION@", with: ver)
    .replace("@LIBM@", with: "-lm")
  fp"{libdir}/pkgconfig".mkdir(true)
  fp"{libdir}/pkgconfig/expat.pc".write(pc)
}

## Exported declaration `build`.
export proc build(dest: Path) [fs, process, env, error] {
  configure_header()
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let library = make.c_shared_library({
    cc,
    triple,
    cflags: ["-O3", "-DNDEBUG", "-fno-strict-aliasing", "-Wimplicit-fallthrough", "-fvisibility=hidden"],
    defs: ["-DXML_ENABLE_VISIBILITY=1", "-Dexpat_EXPORTS"],
    includes: ["-I.", "-Ilib"],
    root: p".",
    sources: [p"lib/xcs.c", p"lib/xmlparse.c", p"lib/xmlrole.c", p"lib/xmltok.c", p"lib/random_getentropy.c", p"lib/random_getrandom.c"],
    out_dir: p"obj",
    out: p"obj/libexpat.so.1.14.0",
    soname: "libexpat.so.1",
    ldflags: ["-Wl,-z,now", "-Wl,-z,relro", "-Wl,--no-as-needed", "-lm"],
    deps: [],
  })
  make.run_tasks(library.tasks, make.jobs()?)
  let libdir = fp"{dest}/usr/lib"
  fs.install(library.output, fp"{libdir}/libexpat.so.1.14.0", 0o755, parents: true, overwrite: true)
  fp"{libdir}/libexpat.so.1".remove()
  fp"{libdir}/libexpat.so".remove()
  fp"{libdir}/libexpat.so.1".symlink(to: p"libexpat.so.1.14.0")
  fp"{libdir}/libexpat.so".symlink(to: p"libexpat.so.1")
  for header in ["expat.h", "expat_external.h"] {
    fs.install(fp"lib/{header}", fp"{dest}/usr/include/{header}", 0o644, parents: true, overwrite: true)
  }
  fs.install(p"expat_config.h", fp"{dest}/usr/include/expat_config.h", 0o644, parents: true, overwrite: true)
  for doc in ["AUTHORS", "Changes"] {
    let output = if doc == "Changes" { "changelog" } else { doc }
    fs.install(fp"{doc}", fp"{dest}/usr/share/doc/expat/{output}", 0o644, parents: true, overwrite: true)
  }
  install_pc(libdir)
  install_cmake_metadata(dest)
}
