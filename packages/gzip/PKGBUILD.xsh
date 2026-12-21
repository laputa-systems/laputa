##! GNU gzip, built from the checksum-pinned upstream release with the packaged LLVM and linked statically against musl.
##! The tarball ships its generated `configure`; the build needs only `sh`, `make` and `cc`, no interpreter.
use pm.target as pm_target
use pm.util as pm_util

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
export let mkdeps_host = ["llvm-toolchain"]

## Upstream release archive and checksum.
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
]

## Installed package file tree. Since 1.10 `gunzip`, `zcat` and the other helpers are shell scripts, so only the executable is installed: use `gzip -d` and `gzip -dc`.
export const filetree = [
  {path: p"usr/bin/gzip", kind: "binary"},
]

## Configure, build and install the `gzip` executable.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let arch = pm_util.target_arch()?
  let triple = f"{arch}-linux-musl"
  let cross = pm_util.build_arch()? != arch
  let host = if cross { [f"--host={triple}"] } else { [] }
  let configure: List[Str] = ["/bin/sh", "./configure", "--prefix=/usr", "--disable-nls", @host]

  env ({CC: f"{cc}", CFLAGS: "-O2", LDFLAGS: "-static"}) {
    run @configure
    run make "-j4" "ACLOCAL=:" "AUTOCONF=:" "AUTOMAKE=:" "AUTOHEADER=:" "MAKEINFO=:"
  }

  fs.install(p"gzip", fp"{dest}/usr/bin/gzip", 0o755, parents: true, overwrite: true)
}
