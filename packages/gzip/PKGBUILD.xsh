##! GNU gzip, built from the checksum-pinned upstream release with the packaged LLVM and linked statically against musl.
##! The tarball ships its generated `configure`; the build needs only the declared shell, `make` and `cc`, no interpreter.
use pm.target as pm_target
use pm.types

## Package name.
export const name = "gzip"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The GNU gzip release.
export const ver = "1.15"

## Package release revision.
export const rel = "1"

## The executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies.
export let mkdeps_host = ["llvm-toolchain", "make", "epsh"]

## Upstream release and ARM64 header ordering fix.
export let upstream_sources = [
  {
    source: p"https://ftp.gnu.org/gnu/gzip/gzip-VERSION.tar.xz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "all", sha256: "9aa0cc780dec156b8282844833b342ab7cb08c25d2cd9a1869cdd0df31deff48"},
    ],
  },
  {
    source: p"patches/signal-before-gzip.patch",
    kind: "auto",
    architectures: ["aarch64"],
    checksums: [
      {arch: "aarch64", sha256: "f03043035843d8a9de640148865e5fa8457f1fd9780e3a711b2cd913ca1b07ad"},
    ],
  },
]

## Installed package file tree. Since 1.10 `gunzip`, `zcat` and the other helpers are shell scripts, so only the executable is installed: use `gzip -d` and `gzip -dc`.
export const filetree = [
  {path: p"usr/bin/gzip", kind: "binary"},
]

## Configure, build and install the `gzip` executable.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let target = pm_target.recipe_target()?
  # gzip.h defines head as a macro. ARM64 musl uses head as a signal context field.
  if target == types.Aarch64LinuxMusl {
    let _ = patch.apply(p".", p"signal-before-gzip.patch".read_text()?, 1)?
  }
  let triple = types.target_text(target)
  let cross = pm_target.build_target()? != target
  let host = if cross { [f"--host={triple}"] } else { [] }
  let shell = process.which("epsh")?
  let configure: List[Str] = [shell.display(), "./configure", "--prefix=/usr", "--disable-nls", @host]

  env ({CC: f"{cc}", CFLAGS: "-O2", LDFLAGS: "-static", CONFIG_SHELL: shell.display()}) {
    run @configure
    run make "-j4" f"SHELL={shell}" "ACLOCAL=:" "AUTOCONF=:" "AUTOMAKE=:" "AUTOHEADER=:" "MAKEINFO=:"
  }

  fs.install(p"gzip", fp"{dest}/usr/bin/gzip", 0o755, parents: true, overwrite: true)
}
