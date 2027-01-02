##! gluon package: the in-tree Rust Meson front end and Ninja executor.
use packages.rust-nightly.PKGBUILD as rust_nightly
use pm.rust as pm_rust
use pm.target as pm_target

error GluonBuildError = MissingRustStd(path: Str)

## Package recipe export.
export const name = "gluon"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
## The Rust port's own version.
export const ver = "0.1.0"

## Package recipe export.
export const rel = "2"

## Package recipe export.
## The binary links libc only (the password check calls the system libcrypt
## in musl).
export const deps = ["musl"]

## Package recipe export.
export const mkdeps_host = ["rust-nightly", "llvm-toolchain"]

## Package recipe export.
## The Rust port lives in this monorepo as a top-level tree; the recipe
## addresses it as a `repository/` source, which the PM resolves against
## the checkout root and hashes into the plan fingerprint, so no URL pin
## is needed. The Cargo.lock pin vendors every locked crates.io crate
## beside the tree; the PM verifies each crate against Cargo.lock.
export let upstream_sources = [
  {
    source: p"repository/gluon",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/gluon/Cargo.lock => vendor",
    kind: "cargo-vendor",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  rust_nightly.upstream_sources[2],
]

## Package recipe export.
export const filetree = [
  {
    path: p"usr/bin/meson",
    kind: "binary",
  },
  {
    path: p"usr/bin/ninja",
    kind: "binary",
  },
]

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let target = pm_target.recipe_target()?
  let build_root = fp"{e"XSH_PM_BUILD_ROOT" ?? ""}"
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { cc.parent.parent }
  var libdir = fp"{target_root}/usr/lib"

  if ! libdir.exists() {
    libdir = fp"{cc.parent.parent}/lib"
  }

  let triple = pm_target.rust_triple(target)?
  let host_cc = if fp"{build_root}/usr/bin/cc".exists() { fp"{build_root}/usr/bin/cc" } else { cc }
  let host_libdir = fp"{build_root}/usr/lib"
  let target_rustlib = fp"rust-std/rust-std-{triple}/lib/rustlib/{triple}"
  let toolchain = fp"{host_cc.parent.parent}/lib/rust-nightly"
  let cargo = fp"{toolchain}/bin/cargo"
  let staged_rustlib = fp"{toolchain}/lib/rustlib/{triple}"

  if ! fp"{staged_rustlib}/lib".exists() {
    guard target_rustlib.exists() else {
      return Err(GluonBuildError.MissingRustStd(target_rustlib.display()))
    }

    pm_rust.rust_stage_standard_library(target_rustlib, staged_rustlib)
  }

  # panic=abort keeps unwinding (and the libgcc runtime) out of the image.
  # -crt-static selects the dynamic CRT (with an INTERP): the Laputa musl
  # package ships libc.so but no libc.a, so a fully static Rust link has no
  # static libc to close against.
  let target_rustflags = f"-C panic=abort -C target-feature=-crt-static -C linker={cc} -L native={libdir} -C link-arg=-static-libgcc -C link-arg=-Wl,--as-needed"
  let host_rustflags = f"-C target-feature=-crt-static -C linker={host_cc} -L native={host_libdir} -C link-arg=-static-libgcc -C link-arg=-Wl,--as-needed"

  # The port carries no container cargo config; the recipe supplies its own
  # link flags below. Tolerate its absence on future pins.
  p".cargo/config.toml".remove()

  let current_path = e"PATH" ?? ""
  let cargo_path = f"{toolchain}/bin:{host_cc.parent}:{current_path}"

  env ({
    PATH: cargo_path,
    CC: host_cc.display(),
    HOST_CC: host_cc.display(),
    CARGO_HOME: fp"{fs.cwd()?}/.cargo-home".display(),
    CARGO_HOST_LINKER: host_cc.display(),
    CARGO_HOST_RUSTFLAGS: host_rustflags,
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: target_rustflags,
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: target_rustflags,
  }) {
    run $cargo "-Zhost-config" "-Ztarget-applies-to-host" build "--offline" "--locked" "--config" "source.crates-io.replace-with=\"vendored-sources\"" "--config" \
      "source.vendored-sources.directory=\"vendor\"" "--config" "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" \
      "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" "source.laputa-registry.replace-with=\"vendored-sources\"" "--release" "--target" $triple "--bin" "meson" "--bin" "ninja"
  }

  for tool in ["meson", "ninja"] {
    fs.install(fp"target/{triple}/release/{tool}", fp"{dest}/usr/bin/{tool}", 0o755, parents: true, overwrite: true)
  }
}
