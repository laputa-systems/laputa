##! alsa-lib's own player and recorder. Only the sound drill installs them, to prove that programs of alsa-lib share the desktop's sound.
use pm.util as pm_util
use vmlib.c_build as make

## Exported declaration `name`.
export const name = "alsa-utils-minimal"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1.2.16"

## Exported declaration `rel`.
export const rel = "3"

## Exported declaration `deps`.
export const deps = ["musl", "alsa-lib"]

## Exported declaration `mkdeps_host`.
export const mkdeps_host = ["llvm-toolchain"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"https://www.alsa-project.org/files/pub/utils/alsa-utils-VERSION.tar.bz2",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "092399d5e8749a1d5e188e393157521cec4b75693b60ebb79bbce728cff2232c",
      },
    ],
  },
]

## Exported declaration `filetree`.
export const filetree = [
  {
    path: p"usr/bin/aplay",
    kind: "binary",
  },
  {
    path: p"usr/bin/arecord",
    kind: "symlink",
  },
]

# Captured from upstream `./configure --prefix=/usr --disable-nls
# --disable-alsamixer --disable-bat --disable-alsaconf
# --disable-nhlt --disable-xmlto --disable-rst2man --without-curses
# --with-alsactl-lock-dir=/run/lock --with-systemdsystemunitdir=no` against
# this alsa-lib on an x86_64 musl host with clang, reduced to the defines the
# built tools read. ENABLE_NLS stays undefined, so gettext.h maps every
# message to itself. The release tarball ships include/version.h.
proc write_aconfig_h() [fs, error] {
  p"include/aconfig.h".write(
    f"""#ifndef LAPUTA_ALSA_UTILS_ACONFIG_H
#define LAPUTA_ALSA_UTILS_ACONFIG_H

#define ALSA_TOPOLOGY_PLUGIN_DIR "/usr/lib/alsa-topology"
#define DATADIR "/usr/share/alsa"
#define HAVE_ALSA_MIXER_H 1
#define HAVE_ALSA_PCM_H 1
#define HAVE_ALSA_RAWMIDI_H 1
#define HAVE_ALSA_SEQ_H 1
#define HAVE_ALSA_TOPOLOGY_H 1
#define HAVE_ALSA_USE_CASE_H 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_DLFCN_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIBRT 1
#define HAVE_MALLOC_H 1
#define HAVE_MEMFD_CREATE 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define PACKAGE "alsa-utils"
#define PACKAGE_BUGREPORT ""
#define PACKAGE_NAME "alsa-utils"
#define PACKAGE_STRING "alsa-utils {ver}"
#define PACKAGE_TARNAME "alsa-utils"
#define PACKAGE_URL ""
#define PACKAGE_VERSION "{ver}"
#define SOUNDSDIR "/usr/share/sounds/alsa"
#define STDC_HEADERS 1
#define VERSION "{ver}"

#endif
""",
  )
}

## Exported declaration `build`.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  write_aconfig_h()
  let target = make.c_program({
    cc,
    triple: f"{pm_util.target_arch()?}-linux-musl",
    cflags: ["-O2", "-DHAVE_CONFIG_H", "-Iinclude"],
    defs: [],
    includes: [],
    root: p".",
    sources: [p"aplay/aplay.c"],
    out_dir: p"obj/aplay",
    out: p"obj/bin/aplay",
    libs: [],
    ldflags: ["-lasound"],
    deps: [],
  })
  make.run_tasks(target.tasks, make.jobs()?)
  fs.install(target.output, fp"{dest}/usr/bin/aplay", 0o755, parents: true, overwrite: true)
  fp"{dest}/usr/bin/arecord".symlink(to: p"aplay")
}
