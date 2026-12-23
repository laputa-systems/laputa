##! The standalone epsh POSIX shell, built from the owned ish producer at a pinned master commit.
##! The Developer profile links it as /usr/bin/sh.
use pm.target as pm_target

## Package name.
export const name = "epsh"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The epsh crate version.
export const ver = "0.0.9"

## Package release revision.
export const rel = "1"

## The executable is static; it links no shared library.
export const deps: List[Str] = []

## The static libc and CRT objects the shell links.
export const mkdeps_target = ["musl"]

## Host-side build dependencies. epsh uses library features that only a nightly toolchain has, the one XSH is built with.
export let mkdeps_host = ["rust-nightly", "llvm-toolchain"]

## The ish commit (the merge of ish#113, which makes scripts behave as in a POSIX sh) and its locked crate set.
export let upstream_sources = [
  {
    source: p"https://github.com/joshuarli/ish/archive/67b944be3413c14cd8fcb6f2390bab9c5aaf17b1.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "all", sha256: "e1083984d4eedd1c4571172e5640ec7a62f2c30ec475604257b55d63efface0f"},
    ],
  },
  {
    source: p"https://raw.githubusercontent.com/joshuarli/ish/67b944be3413c14cd8fcb6f2390bab9c5aaf17b1/Cargo.lock => cargo-crates",
    kind: "cargo-vendor",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "all", sha256: "8691f01901f709b65f3fcb88be2d1e829baa64ff88d3ea336cf6ce28318abc87"},
    ],
  },
]

## Installed package file tree.
export const filetree = [{path: p"usr/bin/epsh", kind: "binary"}]

## Build the `epsh` executable natively from the workspace with the locked, vendored crates.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let target = pm_target.recipe_target()?
  let triple = pm_target.rust_triple(target)?
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { cc.parent.parent }
  var libdir = fp"{target_root}/usr/lib"

  if ! libdir.exists() {
    libdir = fp"{cc.parent.parent}/lib"
  }

  let toolchain = fp"{cc.parent.parent}/lib/rust-nightly/bin"
  let cargo = if fp"{toolchain}/cargo".exists() { fp"{toolchain}/cargo" } else { process.which("cargo")? }
  let rustc = if fp"{toolchain}/rustc".exists() { fp"{toolchain}/rustc" } else { process.which("rustc")? }

  # rustc links a musl target against the libc bundled with the toolchain unless
  # link-self-contained is off; the shell must link the patched musl package.
  # The remap keeps the random build directory out of panic messages, so a rebuild gives the same bytes.
  let rustflags = f"-C panic=abort -C target-feature=+crt-static -C link-self-contained=no -C linker={cc} -L native={libdir} --remap-path-prefix={fs.cwd()?}=/build/epsh"

  p".cargo/config.toml".remove()

  env ({
    PATH: f"{cc.parent}:{toolchain}:{e"PATH" ?? ""}",
    CC: cc.display(),
    RUSTC: rustc.display(),
    CARGO_HOME: fp"{fs.cwd()?}/.cargo-home".display(),
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: rustflags,
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: rustflags,
  }) {
    run $cargo build "--offline" "--locked" "--config" "source.crates-io.replace-with=\"vendored-sources\"" "--config" \
      "source.vendored-sources.directory=\"cargo-crates\"" "--profile" "dist" "--target" $triple "-p" "epsh" "--bin" "epsh"
  }

  fs.install(fp"target/{triple}/dist/epsh", fp"{dest}/usr/bin/epsh", 0o755, parents: true, overwrite: true)
}
