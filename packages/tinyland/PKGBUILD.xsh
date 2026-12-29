##! XSH module `tinyland` package and build operations.
use packages.upstream_pins
use pm.rust as pm_rust
use pm.target as pm_target
use pm.types
use pm.util as pm_util

error TinylandBuildError = MissingRustStd(path: Str)

## Package recipe export.
export const name = "tinyland"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "0.1.0"

## Package recipe export.
export const rel = "22"

## Runtime broker and C runtime.
export const deps = ["musl", "laputa-seat"]

## XKB data is a runtime lookup, not a link input.
export const runtime_only_deps = ["xkeyboard-config"]

## Package recipe export.
export const mkdeps_host = ["cargo", "llvm-toolchain"]

## Pinned independent compositor workspace.
export let upstream_sources = upstream_pins.tinyland_workspace_sources

## Package recipe export.
export const filetree = [
  {path: p"usr/bin/tinyland", kind: "binary"},
  {path: p"usr/share/tinyland/desktop.conf", kind: "file"},
]

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let cargo = process.which("cargo")?
  let cc = process.which("cc")?
  let target = pm_target.recipe_target()?
  let build_root = fp"{e"XSH_PM_BUILD_ROOT" ?? ""}"
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { cc.parent.parent }
  var libdir = fp"{target_root}/usr/lib"

  if ! libdir.exists() {
    libdir = fp"{cc.parent.parent}/lib"
  }

  let build_target = pm_target.build_target()?
  let triple = pm_target.rust_triple(target)?
  let host_cc = if fp"{build_root}/usr/bin/cc".exists() { fp"{build_root}/usr/bin/cc" } else { cc }
  let host_libdir = fp"{build_root}/usr/lib"
  let target_rustlib = fp"rust-std/rust-std-{triple}/lib/rustlib/{triple}"
  let staged_rustlib = fp"{target_root}/usr/lib/rustlib/{triple}"

  if ! fp"{staged_rustlib}/lib".exists() {
    guard target_rustlib.exists() else {
      return Err(TinylandBuildError.MissingRustStd(target_rustlib.display()))
    }

    pm_rust.rust_stage_standard_library(target_rustlib, staged_rustlib)
  }

  # panic=abort keeps unwinding (and the libgcc runtime) out of the image.
  # -crt-static selects the dynamic CRT (with an INTERP) like the harness
  # build: a static-PIE binary must not carry DT_NEEDED entries, and the
  # proof's explicit-loader run is only sound for real dynamics.
  # KBVM is pure Rust; no native XKB link patching is needed.
  let target_rustflags = f"-C panic=abort -C target-feature=-crt-static -C linker={cc} -L native={libdir} -C link-arg=-static-libgcc -C link-arg=-Wl,--as-needed"
  let host_rustflags = f"-C panic=abort -C target-feature=-crt-static -C linker={host_cc} -L native={host_libdir} -C link-arg=-static-libgcc -C link-arg=-Wl,--as-needed"
  let aarch64_rustflags = match target {
    types.Aarch64LinuxMusl => target_rustflags
    types.X86_64LinuxMusl => host_rustflags
    types.TargetReserved => { return Err(types.PmError.PackageContract("unsupported tinyland target")) }
  }

  let x86_64_rustflags = if build_target == .X86_64LinuxMusl and target != build_target {
    host_rustflags
  } else {
    target_rustflags
  }

  let aarch64_linker = match target {
    types.Aarch64LinuxMusl => cc.display()
    types.X86_64LinuxMusl => host_cc.display()
    types.TargetReserved => { return Err(types.PmError.PackageContract("unsupported tinyland target")) }
  }
  let x86_64_linker = match target {
    types.Aarch64LinuxMusl => host_cc.display()
    types.X86_64LinuxMusl => cc.display()
    types.TargetReserved => { return Err(types.PmError.PackageContract("unsupported tinyland target")) }
  }

  # The harness cargo config (mold linker, guest-root search paths, static
  # CRT, proof-only XKB root) does not apply inside the container toolchain;
  # the recipe supplies its own link flags below.
  p".cargo/config.toml".remove()

  let current_path = e"PATH" ?? ""
  let cargo_path = f"{host_cc.parent}:{current_path}"

  env ({
    PATH: cargo_path,
    CC: host_cc.display(),
    HOST_CC: host_cc.display(),
    CARGO_HOME: fp"{fs.cwd()?}/.cargo-home".display(),
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER: aarch64_linker,
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: aarch64_rustflags,
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER: x86_64_linker,
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: x86_64_rustflags,
  }) {
    run $cargo build "--offline" "--locked" "--config" "source.crates-io.replace-with=\"vendored-sources\"" "--config" \
      "source.vendored-sources.directory=\"vendor\"" "--config" \
      "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" \
      "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" \
      "source.laputa-registry.replace-with=\"vendored-sources\"" "--config" "git-kbvm/.cargo-source.toml" "--config" "git-img/.cargo-source.toml" "--release" "--target" $triple "--package" "tinyland" "--bin" "tinyland"
  }

  fs.install(fp"target/{triple}/release/tinyland", fp"{dest}/usr/bin/tinyland", 0o755, parents: true, overwrite: true)
  fs.install(p"tinyland/data/desktop.conf", fp"{dest}/usr/share/tinyland/desktop.conf", 0o644, parents: true, overwrite: true)
}
