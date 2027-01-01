##! Package recipe metadata and build operations.
use pm.util as pm_util
use vmlib.c_build as make

## Package recipe export.
export const name = "zlib"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1.4"

## Package recipe export.
export const rel = "1"

## Package recipe export.
export const deps = ["musl"]

## Package recipe export.
export const mkdeps_host = ["llvm-toolchain"]

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://zlib.net/fossils/zlib-VERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584",
      },
    ],
  },
]

## Package recipe export.
export const filetree = [
  {
    path: p"usr/include/zconf.h",
    kind: "file",
  },
  {
    path: p"usr/include/zlib.h",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIB-shared-release.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIB-shared.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIB-static-release.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIB-static.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIBConfig.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/zlib/ZLIBConfigVersion.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/libz.a",
    kind: "file",
  },
  {
    path: p"usr/lib/libz.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libz.so.1",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libz.so.1.4",
    kind: "binary",
  },
  {
    path: p"usr/lib/pkgconfig/zlib.pc",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/LICENSE",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/algorithm.txt",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/crc-doc.1.0.pdf",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/rfc1950.txt",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/rfc1951.txt",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/rfc1952.txt",
    kind: "file",
  },
  {
    path: p"usr/share/doc/zlib/zlib/txtvsbin.txt",
    kind: "file",
  },
  {
    path: p"usr/share/man/man3/zlib.3",
    kind: "file",
  },
]

# These are the installed CMake package interfaces, not a build graph. Keep
# both component names and their relocatable imported targets for SDK users.
const shared_import = r"""if(NOT TARGET ZLIB::ZLIB)
  get_filename_component(_zlib_real "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
  get_filename_component(_zlib_system "/usr/lib/cmake/zlib" REALPATH)
  if(_zlib_real STREQUAL _zlib_system)
    set(_zlib_prefix "/usr")
  else()
    get_filename_component(_zlib_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
  endif()
  unset(_zlib_real)
  unset(_zlib_system)
  add_library(ZLIB::ZLIB SHARED IMPORTED)
  set_target_properties(ZLIB::ZLIB PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${_zlib_prefix}/include"
    INTERFACE_COMPILE_DEFINITIONS "_LARGEFILE64_SOURCE=1")
  set(_IMPORT_PREFIX "${_zlib_prefix}")
  include("${CMAKE_CURRENT_LIST_DIR}/ZLIB-shared-release.cmake")
  if(NOT EXISTS "${_zlib_prefix}/lib/libz.so.1.4")
    message(FATAL_ERROR "ZLIB::ZLIB references missing ${_zlib_prefix}/lib/libz.so.1.4")
  endif()
  unset(_IMPORT_PREFIX)
  unset(_zlib_prefix)
endif()
"""

const shared_release = r"""set_property(TARGET ZLIB::ZLIB APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
set_target_properties(ZLIB::ZLIB PROPERTIES
  IMPORTED_LOCATION_RELEASE "${_IMPORT_PREFIX}/lib/libz.so.1.4"
  IMPORTED_SONAME_RELEASE "libz.so.1")
"""

const static_import = r"""if(NOT TARGET ZLIB::ZLIBSTATIC)
  get_filename_component(_zlib_real "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
  get_filename_component(_zlib_system "/usr/lib/cmake/zlib" REALPATH)
  if(_zlib_real STREQUAL _zlib_system)
    set(_zlib_prefix "/usr")
  else()
    get_filename_component(_zlib_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
  endif()
  unset(_zlib_real)
  unset(_zlib_system)
  add_library(ZLIB::ZLIBSTATIC STATIC IMPORTED)
  set_target_properties(ZLIB::ZLIBSTATIC PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${_zlib_prefix}/include"
    INTERFACE_COMPILE_DEFINITIONS "_LARGEFILE64_SOURCE=1")
  set(_IMPORT_PREFIX "${_zlib_prefix}")
  include("${CMAKE_CURRENT_LIST_DIR}/ZLIB-static-release.cmake")
  if(NOT EXISTS "${_zlib_prefix}/lib/libz.a")
    message(FATAL_ERROR "ZLIB::ZLIBSTATIC references missing ${_zlib_prefix}/lib/libz.a")
  endif()
  unset(_IMPORT_PREFIX)
  unset(_zlib_prefix)
endif()
"""

const static_release = r"""set_property(TARGET ZLIB::ZLIBSTATIC APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
set_target_properties(ZLIB::ZLIBSTATIC PROPERTIES
  IMPORTED_LINK_INTERFACE_LANGUAGES_RELEASE "C"
  IMPORTED_LOCATION_RELEASE "${_IMPORT_PREFIX}/lib/libz.a")
"""

# AnyNewerVersion and 64-bit pointer-size compatibility, as upstream requests.
const version_config = r"""set(PACKAGE_VERSION "1.4")
if(PACKAGE_FIND_VERSION_RANGE)
  if((PACKAGE_FIND_VERSION_RANGE_MIN STREQUAL "INCLUDE" AND PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION_MIN)
      OR (PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "INCLUDE" AND PACKAGE_VERSION VERSION_GREATER PACKAGE_FIND_VERSION_MAX)
      OR (PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "EXCLUDE" AND PACKAGE_VERSION VERSION_GREATER_EQUAL PACKAGE_FIND_VERSION_MAX))
    set(PACKAGE_VERSION_COMPATIBLE FALSE)
  else()
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
  endif()
elseif(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
else()
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
  if(PACKAGE_FIND_VERSION STREQUAL PACKAGE_VERSION)
    set(PACKAGE_VERSION_EXACT TRUE)
  endif()
endif()
if(NOT "${CMAKE_SIZEOF_VOID_P}" STREQUAL "" AND NOT CMAKE_SIZEOF_VOID_P STREQUAL "8")
  set(PACKAGE_VERSION "${PACKAGE_VERSION} (64bit)")
  set(PACKAGE_VERSION_UNSUITABLE TRUE)
endif()
"""

const sources = [
  p"adler32.c", p"compress.c", p"crc32.c", p"deflate.c", p"gzclose.c",
  p"gzlib.c", p"gzread.c", p"gzwrite.c", p"inflate.c", p"infback.c",
  p"inftrees.c", p"inffast.c", p"trees.c", p"uncompr.c", p"zutil.c",
]

# CMake's Linux/musl probes find stdarg.h, unistd.h, fseeko and off64_t;
# clang supports hidden visibility. Match the installed configured header.
pure configured_header(header: Str) -> Result[Str, Error] {
  guard "#define ZCONF_H\n" in header else {
    fail "zlib: unexpected zconf.h"
  }
  header.replace(
    "#define ZCONF_H\n",
    with: "#define ZCONF_H\n\n/* #undef Z_PREFIX */\n#define HAVE_STDARG_H 1\n#define HAVE_UNISTD_H 1\n",
  )
}

pure configured_pc(template: Str) -> Str {
  template.replace("@CMAKE_INSTALL_PREFIX@", with: "/usr")
    .replace("@pc_libdir@", with: r"${exec_prefix}/lib")
    .replace("@pc_includedir@", with: r"${prefix}/include")
    .replace("@zlib_VERSION@", with: ver)
}

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"

  # The separate include directory ensures ZLIB_BUILD uses this copy.
  let configured = configured_header(p"zconf.h".read_text()?)?
  p"obj/include".mkdir()
  let configured_path = p"obj/include/zconf.h"
  if ! configured_path.exists() or configured_path.read_text()? != configured {
    configured_path.write(configured)
  }

  let flags = ["-O3", "-DNDEBUG"]
  let defs = ["-DZLIB_BUILD", "-DHAVE_HIDDEN", "-D_LARGEFILE64_SOURCE=1"]
  let includes = ["-Iobj/include", "-I."]
  # Upstream uses -fPIC only for the shared target and does not add -DPIC.
  let shared_objects = make.compile_c_tasks(
    cc, triple, flags.push("-fPIC"), defs.push("-DZLIB_DLL"), includes, p".", sources, p"obj/shared",
  )
  let shared_output = p"obj/libz.so.1.4"
  let shared_link = make.link_shared_task(
    cc, triple, shared_objects.objects, "libz.so.1",
    ["-Wl,--version-script,zlib.map", "-Wl,-z,relro,-z,now"], shared_output, shared_objects.deps,
  )
  let link = {...shared_link, inputs: shared_link.inputs.push(p"zlib.map")}
  let static_objects = make.compile_c_tasks(cc, triple, flags, defs, includes, p".", sources, p"obj/static")
  let archive = make.link_archive_task(cc, static_objects.objects, p"obj/libz.a", static_objects.deps)
  make.run_tasks([@shared_objects.tasks, link, @static_objects.tasks, archive], make.jobs()?)

  let libdir = fp"{dest}/usr/lib"
  fs.install(shared_output, fp"{libdir}/libz.so.1.4", 0o755, parents: true, overwrite: true)
  fs.install(p"obj/libz.a", fp"{libdir}/libz.a", 0o644, parents: true, overwrite: true)
  fp"{libdir}/libz.so.1".symlink(to: p"libz.so.1.4")
  fp"{libdir}/libz.so".symlink(to: p"libz.so.1")
  fs.install(p"obj/include/zconf.h", fp"{dest}/usr/include/zconf.h", 0o644, parents: true, overwrite: true)
  fs.install(p"zlib.h", fp"{dest}/usr/include/zlib.h", 0o644, parents: true, overwrite: true)

  let cmakedir = fp"{libdir}/cmake/zlib"
  cmakedir.mkdir()
  fs.install(p"zlibConfig.cmake.in", fp"{cmakedir}/ZLIBConfig.cmake", 0o644, overwrite: true)
  fp"{cmakedir}/ZLIBConfigVersion.cmake".write(version_config, mode: 0o644)
  fp"{cmakedir}/ZLIB-shared.cmake".write(shared_import, mode: 0o644)
  fp"{cmakedir}/ZLIB-shared-release.cmake".write(shared_release, mode: 0o644)
  fp"{cmakedir}/ZLIB-static.cmake".write(static_import, mode: 0o644)
  fp"{cmakedir}/ZLIB-static-release.cmake".write(static_release, mode: 0o644)

  let pc = configured_pc(p"zlib.pc.cmakein".read_text()?)
  fp"{libdir}/pkgconfig".mkdir()
  fp"{libdir}/pkgconfig/zlib.pc".write(pc, mode: 0o644)

  fs.install(p"LICENSE", fp"{dest}/usr/share/doc/zlib/zlib/LICENSE", 0o644, parents: true, overwrite: true)
  for doc in ["algorithm.txt", "crc-doc.1.0.pdf", "rfc1950.txt", "rfc1951.txt", "rfc1952.txt", "txtvsbin.txt"] {
    fs.install(fp"doc/{doc}", fp"{dest}/usr/share/doc/zlib/zlib/{doc}", 0o644, parents: true, overwrite: true)
  }
  fs.install(p"zlib.3", fp"{dest}/usr/share/man/man3/zlib.3", 0o644, parents: true, overwrite: true)
}
