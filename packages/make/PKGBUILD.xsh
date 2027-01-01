##! GNU make, built from the checksum-pinned upstream release with the packaged LLVM and linked statically against musl.
##! The tarball ships its generated `configure` and bootstrap `build.sh`, so the build needs the declared shell and `cc`,
##! not a preinstalled make.
use pm.target as pm_target
use pm.util as pm_util

## Package name.
export const name = "make"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The GNU make release.
export const ver = "4.4.1"

## Package release revision.
export const rel = "1"

## The executable is static; it links no shared library.
export const deps: List[Str] = []

## Host-side build dependencies.
export let mkdeps_host = ["llvm-toolchain", "epsh"]

## Upstream release archive and checksum.
export let upstream_sources = [
  {
    source: p"https://ftp.gnu.org/gnu/make/make-VERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "all", sha256: "dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3"},
    ],
  },
]

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/make", kind: "binary"},
]

## Configure and bootstrap the `make` executable with upstream's `build.sh`.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let shell = process.which("epsh")?
  let arch = pm_util.target_arch()?
  let triple = f"{arch}-linux-musl"
  let cross = pm_util.build_arch()? != arch
  let host = if cross { [f"--host={triple}"] } else { [] }
  let configure: List[Str] = [shell.display(), "./configure", "--prefix=/usr", "--disable-nls", "--without-guile", "--without-libintl-prefix", @host]

  env ({CC: f"{cc}", CFLAGS: "-O2", LDFLAGS: "-static", CONFIG_SHELL: shell.display()}) {
    run @configure
    let status = p"config.status"
    let lines = status.read_text()?.split("\n")
    status.write([f"#!{shell}"].extend(lines[1..]).join("\n"))
    run $shell "build.sh"
  }

  fs.install(p"make", fp"{dest}/usr/bin/make", 0o755, parents: true, overwrite: true)
}
