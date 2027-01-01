##! XSH module `PKGBUILD` package and build operations.
use pm.util as pm_util
use vmlib.c_build as make

## Exported declaration `name`.
export const name = "libevent"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "2.1.13-stable"

## Exported declaration `rel`.
export const rel = "2"

## Exported declaration `deps`.
export const deps = ["musl"]

## Exported declaration `mkdeps_host`.
export const mkdeps_host = ["llvm-toolchain"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"https://github.com/libevent/libevent/releases/download/release-VERSION/libevent-VERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c",
      },
    ],
  },
]

## Exported declaration `filetree`.
export const filetree = [
  {
    path: p"usr/bin/event_rpcgen.py",
    kind: "file",
  },
  {
    path: p"usr/include/evdns.h",
    kind: "file",
  },
  {
    path: p"usr/include/event.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/buffer.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/buffer_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/bufferevent.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/bufferevent_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/bufferevent_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/dns.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/dns_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/dns_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/event-config.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/event.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/event_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/event_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/http.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/http_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/http_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/keyvalq_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/listener.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/rpc.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/rpc_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/rpc_struct.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/tag.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/tag_compat.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/thread.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/util.h",
    kind: "file",
  },
  {
    path: p"usr/include/event2/visibility.h",
    kind: "file",
  },
  {
    path: p"usr/include/evhttp.h",
    kind: "file",
  },
  {
    path: p"usr/include/evrpc.h",
    kind: "file",
  },
  {
    path: p"usr/include/evutil.h",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/libevent/LibeventConfig.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/libevent/LibeventConfigVersion.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/libevent/LibeventTargets-shared-release.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/cmake/libevent/LibeventTargets-shared.cmake",
    kind: "file",
  },
  {
    path: p"usr/lib/libevent-2.1.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent-2.1.so.7",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent-2.1.so.7.0.2",
    kind: "binary",
  },
  {
    path: p"usr/lib/libevent.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_core-2.1.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_core-2.1.so.7",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_core-2.1.so.7.0.2",
    kind: "binary",
  },
  {
    path: p"usr/lib/libevent_core.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_extra-2.1.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_extra-2.1.so.7",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_extra-2.1.so.7.0.2",
    kind: "binary",
  },
  {
    path: p"usr/lib/libevent_extra.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_pthreads-2.1.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_pthreads-2.1.so.7",
    kind: "symlink",
  },
  {
    path: p"usr/lib/libevent_pthreads-2.1.so.7.0.2",
    kind: "binary",
  },
  {
    path: p"usr/lib/libevent_pthreads.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/pkgconfig/libevent.pc",
    kind: "file",
  },
  {
    path: p"usr/lib/pkgconfig/libevent_core.pc",
    kind: "file",
  },
  {
    path: p"usr/lib/pkgconfig/libevent_extra.pc",
    kind: "file",
  },
  {
    path: p"usr/lib/pkgconfig/libevent_pthreads.pc",
    kind: "file",
  },
]

# Both supported Linux musl targets use the same upstream feature set.
pure configure_defines(template: Str, disabled: List[Str]) -> Str {
  var lines = []
  for line in template.split("\n") {
    if line.starts_with("#cmakedefine ") {
      let words = line.words()
      let key = words[1]
      if key in disabled {
        lines += [f"/* #undef {key} */"]
      } else {
        lines += [line.replace("#cmakedefine", with: "#define")]
      }
    } else {
      lines += [line]
    }
  }
  lines.join("\n")
}

proc public_config() -> Result[Str, Error] {
  let disabled = """
EVENT__DISABLE_DEBUG_MODE EVENT__DISABLE_MM_REPLACEMENT EVENT__DISABLE_THREAD_SUPPORT
EVENT__HAVE_ARC4RANDOM EVENT__HAVE_ARC4RANDOM_BUF EVENT__HAVE_ARC4RANDOM_ADDRANDOM
EVENT__DNS_USE_GETTIMEOFDAY_FOR_ID EVENT__DNS_USE_FTIME_FOR_ID EVENT__HAVE_DEVPOLL
EVENT__HAVE_TAILQFOREACH EVENT__HAVE_EVENT_PORTS EVENT__HAVE_GETHOSTBYNAME_R_3_ARG
EVENT__HAVE_GETHOSTBYNAME_R_5_ARG EVENT__HAVE_KQUEUE EVENT__HAVE_LIBZ
EVENT__HAVE_MACH_ABSOLUTE_TIME EVENT__HAVE_MACH_MACH_TIME_H EVENT__HAVE_MACH_MACH_H
EVENT__HAVE_NETINET_IN6_H EVENT__HAVE_AFUNIX_H EVENT__HAVE_OPENSSL EVENT__HAVE_PORT_CREATE
EVENT__HAVE_PORT_H EVENT__HAVE_SPLICE EVENT__HAVE__GMTIME64_S EVENT__HAVE__GMTIME64
EVENT__HAVE_STRUCT_SOCKADDR_IN6_SIN6_LEN EVENT__HAVE_STRUCT_SOCKADDR_IN_SIN_LEN
EVENT__HAVE_STRUCT_SOCKADDR_STORAGE___SS_FAMILY EVENT__HAVE_SYSCTL EVENT__HAVE_SYS_EVENT_H
EVENT__HAVE_SYS_QUEUE_H EVENT__HAVE_SYS_SYSCTL_H EVENT__HAVE_WORKING_KQUEUE EVENT__TIME_WITH_SYS_TIME
""".words()
  var text = configure_defines(p"event-config.h.cmake".read_text()?, disabled)
    .replace(r"${EVENT__PTHREAD_CREATE_JOINABLE}", with: "")
  let values: Map[Str] = {
    EVENT_NUMERIC_VERSION: "0x02010d00", EVENT_PACKAGE_VERSION: "2.1.13",
    EVENT_VERSION_MAJOR: "2", EVENT_VERSION_MINOR: "1", EVENT_VERSION_PATCH: "13", EVENT_VERSION: ver,
    EVENT__HAVE_DECL_CTL_KERN: "0", EVENT__HAVE_DECL_KERN_ARND: "0",
    EVENT__SIZEOF_PTHREAD_T: "8", EVENT__SIZEOF_INT: "4", EVENT__SIZEOF_LONG: "8",
    EVENT__SIZEOF_LONG_LONG: "8", EVENT__SIZEOF_OFF_T: "8", EVENT__SIZEOF_SSIZE_T: "8",
    EVENT__SIZEOF_SHORT: "2", EVENT__SIZEOF_SIZE_T: "8", EVENT__SIZEOF_SOCKLEN_T: "4",
    EVENT__SIZEOF_VOID_P: "8", EVENT__inline: "inline", EVENT__size_t: "size_t",
    EVENT__socklen_t: "socklen_t", EVENT__ssize_t: "ssize_t",
  }
  for {key, value} in values {
    text = text.replace(f"@{key}@", with: value)
  }
  text
}

proc prepare_headers() {
  p"build/include/event2".mkdir(true)
  p"build/include/event2/event-config.h".write(public_config()?)
  let private_template = p"evconfig-private.h.cmake".read_text()?
  let disabled = "_ALL_SOURCE _GNU_SOURCE _POSIX_PTHREAD_SEMANTICS _TANDEM_SOURCE __EXTENSIONS__ _FILE_OFFSET_BITS _LARGE_FILES _MINIX _POSIX_1_SOURCE _POSIX_SOURCE __EXT_POSIX2".words()
  p"build/include/evconfig-private.h".write(configure_defines(private_template, disabled))
}

proc install_metadata(dest: Path) {
  let pcdir = fp"{dest}/usr/lib/pkgconfig"
  pcdir.mkdir(true)
  for libname in ["event", "event_core", "event_extra", "event_pthreads"] {
    var text = fp"lib{libname}.pc.in".read_text()?
    let values: Map[Str] = {prefix: "/usr", exec_prefix: "/usr", libdir: "/usr/lib", includedir: "/usr/include", VERSION: "2.1.13", LIBS: "", PTHREAD_LIBS: "", PTHREAD_CFLAGS: ""}
    for {key, value} in values {
      text = text.replace(f"@{key}@", with: value)
    }
    fp"{pcdir}/lib{libname}.pc".write(text)
  }

  let cmakedir = fp"{dest}/usr/lib/cmake/libevent"
  cmakedir.mkdir(true)
  var config = p"cmake/LibeventConfig.cmake.in".read_text()?
  let values: Map[Str] = {CONFIG_FOR_INSTALL_TREE: "1", EVENT_PACKAGE_VERSION: "2.1.13", LIBEVENT_STATIC_LIBRARIES: "", LIBEVENT_SHARED_LIBRARIES: "core;extra;pthreads", EVENT_LIBRARY_SHARED: "ON", EVENT__INCLUDE_DIRS: ""}
  for {key, value} in values {
    config = config.replace(f"@{key}@", with: value)
  }
  fp"{cmakedir}/LibeventConfig.cmake".write(config)
  let version = p"cmake/LibeventConfigVersion.cmake.in".read_text()?.replace("@EVENT_PACKAGE_VERSION@", with: "2.1.13")
  fp"{cmakedir}/LibeventConfigVersion.cmake".write(version)

  # Extra and pthreads carry the same transitive core dependency as upstream.
  let head = r"""get_filename_component(_event_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
foreach(_component core extra pthreads)
  if(NOT TARGET libevent::${_component})
    add_library(libevent::${_component} SHARED IMPORTED)
    set_target_properties(libevent::${_component} PROPERTIES INTERFACE_INCLUDE_DIRECTORIES "${_event_prefix}/include")
    if(NOT _component STREQUAL "core")
      set_target_properties(libevent::${_component} PROPERTIES INTERFACE_LINK_LIBRARIES "libevent::core")
    endif()
  endif()
endforeach()
include("${CMAKE_CURRENT_LIST_DIR}/LibeventTargets-shared-release.cmake")
unset(_event_prefix)
"""
  fp"{cmakedir}/LibeventTargets-shared.cmake".write(head)
  let release = r"""get_filename_component(_event_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
foreach(_component core extra pthreads)
  set_property(TARGET libevent::${_component} APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
  set_target_properties(libevent::${_component} PROPERTIES
    IMPORTED_LOCATION_RELEASE "${_event_prefix}/lib/libevent_${_component}-2.1.so.7.0.2"
    IMPORTED_SONAME_RELEASE "libevent_${_component}-2.1.so.7")
endforeach()
unset(_event_prefix)
"""
  fp"{cmakedir}/LibeventTargets-shared-release.cmake".write(release)
}

proc library(cc: Path, triple: Str, libname: Str, sources: List[Path], dependencies: List[Str], core: Bool) -> make.CTarget {
  let ldflags = if core {
    ["-Wl,-rpath,/usr/lib", "-Wl,--no-as-needed", "-Lbuild/lib", "-l:libevent_core-2.1.so.7.0.2"]
  } else {
    ["-Wl,-rpath,/usr/lib"]
  }
  make.c_shared_library({
    cc, triple,
    cflags: ["-O3", "-DNDEBUG", "-fno-strict-aliasing", "-fvisibility=hidden"],
    defs: ["-DHAVE_CONFIG_H", f"-D{libname}_shared_EXPORTS"],
    includes: ["-Ibuild/include", "-Iinclude", "-Icompat", "-I."],
    root: p".", sources, out_dir: fp"build/obj/{libname}",
    out: fp"build/lib/lib{libname}-2.1.so.7.0.2", soname: f"lib{libname}-2.1.so.7",
    ldflags, deps: dependencies,
  })
}

## Build upstream's reduced shared libraries without a build-system interpreter.
export proc build(dest: Path) [fs, process, env, error] {
  prepare_headers()
  p"build/lib".mkdir(true)
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let core_sources = [fp"{s}" for s in """
buffer.c bufferevent.c bufferevent_filter.c bufferevent_pair.c bufferevent_ratelim.c
bufferevent_sock.c event.c evmap.c evthread.c evutil.c evutil_rand.c evutil_time.c
listener.c log.c signal.c strlcpy.c select.c poll.c epoll.c
""".words()]
  let extra_sources = [fp"{s}" for s in "event_tagging.c http.c evdns.c evrpc.c".words()]
  let core = library(cc, triple, "event_core", core_sources, [], false)
  let extra = library(cc, triple, "event_extra", extra_sources, [core.output.display()], true)
  let pthreads = library(cc, triple, "event_pthreads", [p"evthread_pthread.c"], [core.output.display()], true)
  # Upstream's add_event_library macro retains INNER_LIBRARIES from pthreads
  # when it creates the historical combined library.
  let combined = library(cc, triple, "event", core_sources.extend(extra_sources), [core.output.display()], true)
  make.run_tasks(core.tasks.extend(extra.tasks).extend(pthreads.tasks).extend(combined.tasks), make.jobs()?)

  let libdir = fp"{dest}/usr/lib"
  libdir.mkdir(true)
  for libname in ["event", "event_core", "event_extra", "event_pthreads"] {
    let full = f"lib{libname}-2.1.so.7.0.2"
    fs.install(fp"build/lib/{full}", fp"{libdir}/{full}", 0o755, parents: true, overwrite: true)
    fp"{libdir}/lib{libname}-2.1.so.7".symlink(to: fp"{full}")
    fp"{libdir}/lib{libname}-2.1.so".symlink(to: fp"lib{libname}-2.1.so.7")
    fp"{libdir}/lib{libname}.so".symlink(to: fp"{full}")
  }
  for header in ["evdns.h", "event.h", "evhttp.h", "evrpc.h", "evutil.h"] {
    fs.install(fp"include/{header}", fp"{dest}/usr/include/{header}", 0o644, parents: true, overwrite: true)
  }
  make.install_header_tree(p"include/event2", fp"{dest}/usr/include/event2", [p"bufferevent_ssl.h"])
  fs.install(p"build/include/event2/event-config.h", fp"{dest}/usr/include/event2/event-config.h", 0o644, parents: true, overwrite: true)
  fs.install(p"event_rpcgen.py", fp"{dest}/usr/bin/event_rpcgen.py", 0o755, parents: true, overwrite: true)
  install_metadata(dest)
}
